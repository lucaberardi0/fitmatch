#!/usr/bin/env python3
"""
FitMatch Focused Sports-Tech Indexer
====================================
Indexes running watches, heart rate straps/sensors, bone-conduction sports headphones,
cycling computers/radars, headlamps, and recovery electronics across:
1. The 3 new specialist stores (`all4cycling`, `evolutionbikes`, `irun`).
2. Targeted sports-tech categories/queries across the 14 capable existing multi-brand stores.

Filters strictly to sports-tech & related gear categories so unrelated footwear/apparel
never bloats the database.
"""

from __future__ import annotations

import argparse
import json
import logging
import os
import sys
import time
import urllib.parse
from collections import Counter
from typing import Any, Dict, List, Optional, Tuple

from bs4 import BeautifulSoup
from dotenv import load_dotenv

sys.path.insert(0, os.path.abspath(os.path.join(os.path.dirname(__file__), "..")))
load_dotenv(os.path.join(os.path.dirname(__file__), "..", ".env"))

from fitmatch.crawler import CategoryCrawler
from fitmatch.db import Database
from fitmatch.matcher.normalizer import ProductNormalizer
from fitmatch.models import Offer, normalize_sizes
from fitmatch.scrapers.registry import ScraperRegistry

logging.basicConfig(level=logging.INFO, format="%(asctime)s [%(levelname)s] %(name)s: %(message)s")
logger = logging.getLogger("fitmatch.index_sports_tech")

SPORTS_TECH_CATEGORIES = {
    "gps_watch",
    "sensor",
    "strap",
    "cycling",
    "gear",
    "case",
    "mount",
    "fitness",
    "trainer",
    "pack",
}

NEW_SPECIALIST_STORES = ["all4cycling", "evolutionbikes", "irun"]

EXISTING_TECH_STORES = [
    "cisalfa",
    "maxisport",
    "misterrunning",
    "nencini",
    "top4running",
    "deporvillage",
    "alltricks",
    "decathlon",
    "sportler",
    "tradeinn",
    "df_sportspecialist",
    "intersport",
    "sportit",
    "nonsolosport",
]

TECH_QUERIES_SHORT = [
    "garmin",
    "forerunner",
    "fenix",
    "polar",
    "suunto",
    "coros",
    "fascia cardio",
    "hrm",
    "cardiofrequenzimetro",
    "shokz",
    "wahoo",
]


def _build_batch_entry(
    crawler: CategoryCrawler,
    offer: Offer,
    brand_override: Optional[str] = None,
) -> Optional[Tuple[str, Dict[str, Any]]]:
    if not offer.url or not offer.title or not offer.price or offer.price <= 0:
        return None
    brand = brand_override or crawler.normalizer.extract_brand(offer.title, offer.brand, url=offer.url)
    offer.brand = brand
    category = crawler._detect_category(offer.title, url=offer.url)
    if category not in SPORTS_TECH_CATEGORIES:
        return None
    # Reject generic cycling parts/tires/bikes that aren't sports-tech electronics/watches/sensors/trainers
    tl = offer.title.lower()
    if category == "gear" and not any(
        k in tl
        for k in (
            "shokz", "openrun", "openswim", "openfit", "opendots", "openmove", "opencomm",
            "cuffi", "auricolar", "conduzione ossea", "suunto", "garmin", "polar", "coros",
            "wahoo", "bryton", "magene", "coospo", "igpsport", "compex", "theragun", "hyperice",
            "normatec", "reboots", "lampad", "headlamp", "petzl", "silva", "bilancia", "withings",
            "fascia", "sensore", "cardio",
        )
    ):
        return None
    if category == "cycling" and any(
        k in tl
        for k in (
            "copertone", "copertoni", "pneumatico", "camera d'aria", "catena", "cassetta",
            "pignoni", "pastiglie", "disco freno", "sella", "manubrio", "nastro", "pedali",
            "bicicletta", "bici da corsa", "mtb ", "gravel ",
        )
    ) and not any(
        k in tl
        for k in ("garmin", "edge", "varia", "bryton", "wahoo", "elemnt", "igpsport", "coros", "magene", "hammerhead", "karoo", "ciclocomputer", "favero", "assioma", "rally")
    ):
        return None

    cleaned_title, _ = crawler.normalizer.clean_title(offer.title, brand)
    gender = crawler.normalizer.extract_gender(offer.title, offer.url)
    cluster_key = crawler.normalizer.extract_cluster_key(offer)
    canonical = f"{brand} {cleaned_title}".strip() if brand else cleaned_title
    return category, {
        "cluster_key": cluster_key,
        "canonical_name": canonical,
        "brand": brand,
        "category": category,
        "gender": gender,
        "offer": offer,
    }


def _collect_existing_store_offers(crawler: CategoryCrawler, store_id: str, max_items: int) -> List[Offer]:
    """Fetch sports-tech offers from targeted URLs/collections/queries of an existing store."""
    offers: List[Offer] = []
    seen = set()

    def _add(items: List[Offer]) -> None:
        for o in items:
            if o.url and o.url not in seen and len(offers) < max_items:
                seen.add(o.url)
                offers.append(o)

    if store_id == "cisalfa":
        urls = [
            "https://www.cisalfasport.it/it-it/sport/running/elettronica/",
            "https://www.cisalfasport.it/it-it/sport/ciclismo/elettronica/",
            "https://www.cisalfasport.it/it-it/sport/fitness/elettronica/",
            "https://www.cisalfasport.it/it-it/sport/outdoor/elettronica/",
        ]
        for base_cat in urls:
            for offset in (0, 36, 72):
                if len(offers) >= max_items:
                    break
                html = crawler.cisalfa._fetch_html(f"{base_cat}?start={offset}&sz=36")
                if not html:
                    break
                soup = BeautifulSoup(html, "html.parser")
                tiles = soup.select(".product-tile")
                if not tiles:
                    break
                page_offers: List[Offer] = []
                for tile in tiles:
                    title_el = tile.select_one(".cc-tile__title, .product-tile-title, [itemprop='name']")
                    link_el = tile.select_one("a.cc-tile__url-absolute, a.link")
                    if not title_el or not link_el or not link_el.get("href"):
                        continue
                    title = title_el.get_text(strip=True)
                    purl = urllib.parse.urljoin(crawler.cisalfa.base_url, link_el["href"])
                    sales_val = tile.select_one(".sales .value[content], .sales [content]")
                    price = crawler.cisalfa.parse_price(sales_val["content"]) if sales_val and sales_val.get("content") else None
                    if not price:
                        p_text = tile.select_one(".sales, .price")
                        price = crawler.cisalfa.parse_price(p_text.get_text()) if p_text else None
                    if not price:
                        continue
                    s_val = tile.select_one("s.value[content], .strike .value[content]")
                    orig_price = crawler.cisalfa.parse_price(s_val["content"]) if s_val and s_val.get("content") else None
                    img_el = tile.select_one("img")
                    img_url = (img_el.get("src") or img_el.get("data-src")) if img_el else None
                    pid_el = tile.select_one("[data-itemid]")
                    pid = pid_el["data-itemid"] if pid_el and pid_el.get("data-itemid") else None
                    page_offers.append(Offer(
                        store_id="cisalfa",
                        store_name="Cisalfa Sport",
                        product_id=pid,
                        title=title,
                        brand=crawler.normalizer.extract_brand(title, url=purl),
                        price=price,
                        original_price=orig_price,
                        url=purl,
                        image_url=img_url,
                        gallery_images=[img_url] if img_url else [],
                        in_stock=True,
                    ))
                _add(page_offers)
                if len(tiles) < 36:
                    break

    elif store_id == "maxisport":
        for base_cat in [
            "https://www.maxisport.com/garmin/",
            "https://www.maxisport.com/suunto/",
            "https://www.maxisport.com/sport-running-accessori/",
        ]:
            for page in (1, 2, 3):
                if len(offers) >= max_items:
                    break
                html = crawler.maxisport._fetch_html(f"{base_cat}?p={page}")
                if not html:
                    break
                soup = BeautifulSoup(html, "html.parser")
                items = soup.select(".item.product.product-item")
                if not items:
                    break
                page_offers = []
                for item in items:
                    link_el = item.select_one("a.product-item-link")
                    if not link_el or not link_el.get("href"):
                        continue
                    title = link_el.get_text(strip=True)
                    purl = link_el["href"]
                    p_wrap = item.select_one("[data-price-type='finalPrice']")
                    price = crawler.maxisport.parse_price(p_wrap["data-price-amount"]) if p_wrap and p_wrap.has_attr("data-price-amount") else None
                    if not price:
                        continue
                    o_wrap = item.select_one("[data-price-type='oldPrice']")
                    orig_price = crawler.maxisport.parse_price(o_wrap["data-price-amount"]) if o_wrap and o_wrap.has_attr("data-price-amount") else None
                    img_el = item.select_one("img.product-image-photo, img")
                    img_url = (img_el.get("src") or img_el.get("data-src")) if img_el else None
                    pid_el = item.select_one("[data-product-id]")
                    pid = pid_el["data-product-id"] if pid_el and pid_el.get("data-product-id") else None
                    page_offers.append(Offer(
                        store_id="maxisport",
                        store_name="Maxi Sport",
                        product_id=pid,
                        title=title,
                        brand=crawler.normalizer.extract_brand(title, url=purl),
                        price=price,
                        original_price=orig_price,
                        url=purl,
                        image_url=img_url,
                        gallery_images=[img_url] if img_url else [],
                        in_stock=True,
                    ))
                _add(page_offers)
                if len(items) < 20:
                    break

    elif store_id == "sportler":
        for cat_u in [
            "https://www.sportler.com/it/l/elettronica",
            "https://www.sportler.com/it/l/ciclocomputer",
        ]:
            for page in (1, 2, 3, 4):
                if len(offers) >= max_items:
                    break
                u = f"{cat_u}?page={page}" if page > 1 else cat_u
                html = crawler.sportler._fetch_html(u)
                if not html:
                    break
                parsed = crawler.sportler.parse_listing_boxes(html, limit=max_items)
                if not parsed:
                    break
                _add(parsed)

    elif store_id == "decathlon":
        for q in ["orologio+gps+running", "fascia+cardio", "garmin", "polar", "coros", "suunto", "shokz", "wahoo"]:
            if len(offers) >= max_items:
                break
            u = f"https://www.decathlon.it/search?Ntt={q}"
            html = crawler.decathlon._fetch_html(u)
            if not html:
                continue
            soup = BeautifulSoup(html, "html.parser")
            raw_url_to_sizes = crawler.decathlon.extract_rsc_raw_sizes(soup)
            for art in soup.find_all("article"):
                h2 = art.find("h2")
                title = h2.get_text(strip=True) if h2 else None
                if not title:
                    a_lbl = art.find("a", attrs={"aria-label": True})
                    title = a_lbl["aria-label"].strip() if a_lbl and a_lbl.get("aria-label") else None
                link_el = art.find("a", href=lambda h: h and "/p/" in h)
                if not title or not link_el or not link_el.get("href"):
                    continue
                raw_href = link_el["href"]
                purl = urllib.parse.urljoin(crawler.decathlon.base_url, raw_href)
                price = None
                orig_price = None
                for pb in art.select(".vp-price-amount, [class*='price-amount']"):
                    t = pb.get_text(strip=True)
                    val = crawler.decathlon.parse_price(t)
                    if val:
                        if "precedente" in t.lower() or "prima" in t.lower():
                            orig_price = val
                        else:
                            price = val
                if not price:
                    continue
                if orig_price and orig_price <= price:
                    orig_price = None
                img_el = art.find("img")
                img_url = (img_el.get("src") or img_el.get("data-src")) if img_el else None
                clean_rel = raw_href.split("?")[0]
                raw_sizes = raw_url_to_sizes.get(clean_rel) or raw_url_to_sizes.get(raw_href) or []
                cat_hint = crawler._detect_category(title, url=purl)
                sizes = normalize_sizes(raw_sizes, gender="Unisex", category=cat_hint)
                _add([Offer(
                    store_id="decathlon",
                    store_name="Decathlon",
                    product_id=crawler.decathlon.extract_canonical_product_id(purl),
                    title=title,
                    brand=crawler.normalizer.extract_brand(title),
                    price=price,
                    original_price=orig_price,
                    url=purl,
                    image_url=img_url,
                    available_sizes=sizes,
                    in_stock=True,
                )])

    elif store_id in ("df_sportspecialist", "intersport", "sportit", "nonsolosport"):
        scraper_map = {
            "df_sportspecialist": (
                crawler.df_sport,
                ["elettronica", "running-e-trail-elettronica", "ciclismo-elettronica", "garmin-brand", "suunto-brand", "polar-brand", "shokz-brand", "coros-brand"],
            ),
            "intersport": (
                crawler.intersport,
                ["elettronica", "orologi-multifunzione", "offerte-elettronica", "garmin", "suunto", "polar", "coros"],
            ),
            "sportit": (
                crawler.sportit,
                ["gps-running-attrezzatura", "attrezzatura-polar", "attrezzatura-garmin", "attrezzatura-coros", "cardiofrequenzimetro-fitness-attrezzatura", "orologi-running-attrezzatura"],
            ),
            "nonsolosport": (
                crawler.nonsolosport,
                ["garmin"],
            ),
        }
        scr, cols = scraper_map[store_id]
        for col in cols:
            if len(offers) >= max_items:
                break
            _add(scr.fetch_collection_offers(col, limit=min(150, max_items - len(offers))))
        for q in ("garmin", "polar", "suunto", "coros", "fascia cardio", "shokz"):
            if len(offers) >= max_items:
                break
            _add(scr.search(q, limit=20))

    elif store_id == "alltricks":
        for q in TECH_QUERIES_SHORT:
            if len(offers) >= max_items:
                break
            quoted = urllib.parse.quote(q)
            api_url = f"{crawler.alltricks.api_base}/{quoted}?key={crawler.alltricks.api_key}&num_results_per_page=30&page=1"
            data = crawler.alltricks._fetch_json(api_url)
            results = (data or {}).get("response", {}).get("results", []) if isinstance(data, dict) else []
            page_offers: List[Offer] = []
            for item in results:
                title = item.get("value")
                d = item.get("data") or {}
                raw_url = (d.get("url") or "").split("?")[0].strip()
                raw_price = d.get("sale_price") or d.get("price")
                price = crawler.alltricks.parse_price(raw_price)
                if not title or not price or price <= 0 or price >= crawler.alltricks.MAX_VALID_PRICE or not raw_url:
                    continue
                brand = d.get("brand")
                if not brand or not isinstance(brand, str):
                    brand = None
                brand = crawler.normalizer.extract_brand(title, brand, url=raw_url)
                full_title = f"{brand} {title}" if brand and not title.lower().startswith(brand.lower()) else title
                list_price = crawler.alltricks.parse_price(d.get("price"))
                orig_price = list_price if (list_price and list_price < crawler.alltricks.MAX_VALID_PRICE and list_price > price) else None
                img_url = d.get("image_url")
                pid = crawler.alltricks.extract_canonical_product_id(raw_url, fallback_id=d.get("id") or item.get("variation_id")) or ""
                page_offers.append(Offer(
                    store_id="alltricks",
                    store_name="Alltricks",
                    product_id=pid or None,
                    title=full_title,
                    brand=brand,
                    price=price,
                    original_price=orig_price,
                    url=raw_url,
                    image_url=img_url,
                    gallery_images=[img_url] if img_url else [],
                    in_stock=True,
                ))
            _add(page_offers)

    else:
        # API search stores: misterrunning, nencini, top4running, deporvillage, tradeinn
        scr = getattr(crawler, store_id)
        for q in TECH_QUERIES_SHORT:
            if len(offers) >= max_items:
                break
            _add(scr.search(q, limit=25))

    return offers[:max_items]


def run_sports_tech_indexing(
    stores: Optional[List[str]] = None,
    limit_per_store: int = 350,
    dry_run: bool = False,
) -> Dict[str, Any]:
    t0 = time.time()
    db = Database()
    crawler = CategoryCrawler(db=db, fast_mode=True)

    if not dry_run:
        synced = ScraperRegistry().sync_stores_to_database(db)
        logger.info(f"[SportsTech] Synced {synced} store metadata records.")

    target_stores = stores or (NEW_SPECIALIST_STORES + EXISTING_TECH_STORES)
    per_store_counts: Dict[str, int] = {}
    category_counts: Counter = Counter()

    for sid in target_stores:
        sid_clean = sid.lower().strip()
        s_start = time.time()
        try:
            if sid_clean in NEW_SPECIALIST_STORES and not dry_run:
                cnt = crawler.crawl_store(sid_clean, max_items=limit_per_store, fast_mode=True)
                per_store_counts[sid_clean] = int(cnt or 0)
                logger.info(f"[{sid_clean}] Full specialist crawl indexed {cnt} items in {time.time() - s_start:.1f}s.")
                continue

            if sid_clean in NEW_SPECIALIST_STORES:
                # dry_run for new store via search/collection sample
                scr = getattr(crawler, sid_clean)
                raw_offers = []
                if hasattr(scr, "fetch_collection_offers"):
                    for col in crawler.SHOPIFY_CRAWL_CONFIG.get(sid_clean, {}).get("collections", [])[:4]:
                        raw_offers.extend(scr.fetch_collection_offers(col, limit=50))
                else:
                    for q in ("garmin", "polar", "coros", "shokz", "fascia cardio"):
                        raw_offers.extend(scr.search(q, limit=25))
            else:
                raw_offers = _collect_existing_store_offers(crawler, sid_clean, max_items=limit_per_store)

            batch: List[Dict[str, Any]] = []
            seen_urls = set()
            for off in raw_offers:
                if not off.url or off.url in seen_urls:
                    continue
                seen_urls.add(off.url)
                built = _build_batch_entry(crawler, off)
                if not built:
                    continue
                cat, entry = built
                category_counts[cat] += 1
                batch.append(entry)

            if not dry_run and batch:
                for i in range(0, len(batch), crawler.BATCH_SIZE):
                    db.upsert_offers_batch(batch[i : i + crawler.BATCH_SIZE])
                db.record_crawl_log(sid_clean, "sports_tech", len(batch), time.time() - s_start)

            per_store_counts[sid_clean] = len(batch)
            logger.info(
                f"[{sid_clean}] Sports-tech pass: {len(batch)} tech offers "
                f"(from {len(raw_offers)} fetched) in {time.time() - s_start:.1f}s."
            )
        except Exception as exc:
            logger.error(f"[{sid_clean}] Sports-tech indexing error: {exc}")
            per_store_counts[sid_clean] = 0

    return {
        "dry_run": dry_run,
        "total_indexed": sum(per_store_counts.values()),
        "by_store": per_store_counts,
        "by_category_filtered_pass": dict(category_counts),
        "duration_seconds": round(time.time() - t0, 2),
    }


def main() -> int:
    parser = argparse.ArgumentParser(description="Index running watches, HRMs & sports-tech across partner stores.")
    parser.add_argument("--stores", default="", help="Comma-separated store IDs (default: 3 new + 14 existing)")
    parser.add_argument("--limit-per-store", type=int, default=350)
    parser.add_argument("--dry-run", action="store_true")
    args = parser.parse_args()

    stores = [s.strip() for s in args.stores.split(",") if s.strip()] if args.stores else None
    res = run_sports_tech_indexing(
        stores=stores,
        limit_per_store=args.limit_per_store,
        dry_run=args.dry_run,
    )
    print(json.dumps(res, indent=2, ensure_ascii=False))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
