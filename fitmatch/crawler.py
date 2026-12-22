import math
import re
import time
import logging
import urllib.parse
from typing import List, Dict, Any, Optional
from bs4 import BeautifulSoup
from fitmatch.db import Database
from fitmatch.matcher.normalizer import ProductNormalizer
from fitmatch.models import Offer, normalize_sizes
from fitmatch.scrapers.cisalfa import CisalfaScraper
from fitmatch.scrapers.maxisport import MaxiSportScraper
from fitmatch.scrapers.misterrunning import MisterRunningScraper
from fitmatch.scrapers.nencini import NenciniSportScraper
from fitmatch.scrapers.top4running import Top4RunningScraper
from fitmatch.scrapers.runningwarehouse import RunningWarehouseScraper
from fitmatch.scrapers.deporvillage import DeporvillageScraper
from fitmatch.scrapers.alltricks import AlltricksScraper
from fitmatch.scrapers.decathlon import DecathlonScraper
from fitmatch.scrapers.sportler import SportlerScraper
from fitmatch.scrapers.nike import NikeScraper
from fitmatch.scrapers.adidas import AdidasScraper
from fitmatch.scrapers.puma import PumaScraper
from fitmatch.scrapers.tradeinn import TradeinnScraper
from fitmatch.scrapers.df_sport import DFSportScraper
from fitmatch.scrapers.irun import IRunScraper
from fitmatch.scrapers.mistertennis import MisterTennisScraper
from fitmatch.scrapers.oliunid import OliunidScraper
from fitmatch.scrapers.shopify_stores import (
    SportITScraper,
    TennisPointScraper,
    BasketballStoreScraper,
    NonSoloSportScraper,
    IntersportScraper,
    BshopzoneScraper,
    All4CyclingScraper,
    EvolutionBikesScraper,
    AthleticScraper,
    AnimaSportivaScraper,
    PennenteOutdoorScraper,
    Space23Scraper,
    ProMStoreScraper,
    PadelPROShopScraper,
)

logger = logging.getLogger("fitmatch.crawler")


class CategoryCrawler:
    """Orchestrates comprehensive crawling of multi-store catalogs and indexes products in the database."""

    BATCH_SIZE = 40

    ALL_STORE_IDS: List[str] = [
        "cisalfa",
        "maxisport",
        "misterrunning",
        "nencini",
        "top4running",
        "runningwarehouse",
        "deporvillage",
        "alltricks",
        "decathlon",
        "sportler",
        "nike",
        "adidas",
        "puma",
        "tradeinn",
        "df_sportspecialist",
        "sportit",
        "tennis_point",
        "basketballstore",
        "nonsolosport",
        "intersport",
        "bshopzone",
        "all4cycling",
        "evolutionbikes",
        "irun",
        "mistertennis",
        "oliunid",
        "athletic",
        "animasportiva",
        "pennenteoutdoor",
        "space23",
        "promstore",
        "padelproshop",
    ]

    SHOPIFY_CRAWL_CONFIG: Dict[str, Dict[str, List[str]]] = {
        "sportit": {
            "collections": [
                "running", "padel", "tennis", "nuoto", "sci", "fitness",
                "ciclismo", "trekking", "completi-calcio-abbigliamento", "felpe-calcio-abbigliamento",
                "gps-running-attrezzatura", "attrezzatura-polar", "attrezzatura-garmin",
                "attrezzatura-coros", "cardiofrequenzimetro-fitness-attrezzatura", "orologi-running-attrezzatura",
            ],
            "queries": ["scarpe calcio", "scarpini", "running", "padel", "tennis", "nuoto", "sci", "fitness", "garmin", "polar", "fascia cardio"],
        },
        "tennis_point": {
            "collections": [
                "aktion-10-sale",
                "aktion-deal",
                "all",
            ],
            "queries": ["tennis", "padel", "babolat", "wilson", "head", "yonex", "asics", "scarpe tennis", "racchetta padel"],
        },
        "basketballstore": {
            "collections": ["scarpe-basket", "abbigliamento-basket", "accessori-basket", "palloni-basket", "canotte-basket"],
            "queries": ["jordan", "nike basket", "curry", "spalding", "lebron"],
        },
        "nonsolosport": {
            "collections": [
                "calcio", "calcetto", "basket", "abbigliamento-running",
                "abbigliamento-sci", "abbigliamento-padel-e-tennis", "abbigliamento-trekking", "abbigliamento-training",
                "garmin",
            ],
            "queries": ["scarpe calcio", "scarpe basket", "running", "sci", "nuoto", "garmin"],
        },
        "intersport": {
            "collections": [
                "sci", "abbigliamento-basket", "abbigliamento-calcetto", "abbigliamento-ciclismo",
                "abbigliamento-tennis", "abbigliamento-padel", "abbigliamento-fitness-e-palestra",
                "abbigliamento-trekking", "nuoto",
                "elettronica", "orologi-multifunzione", "offerte-elettronica",
                "garmin", "suunto", "polar", "coros",
            ],
            "queries": ["running", "salomon", "nike", "sci", "nuoto", "calcio", "garmin", "suunto", "polar", "fascia cardio"],
        },
        "df_sportspecialist": {
            "collections": [
                "running-e-trail-running",
                "trail-running",
                "scarpe-per-lo-sport-uomo",
                "calzature-donna",
                "montagna-trekking",
                "ciclismo",
                "sport-invernali-sci-discesa",
                "attrezzatura-sportiva-uomo",
                "saldi",
                "elettronica",
                "running-e-trail-elettronica",
                "ciclismo-elettronica",
                "garmin-brand",
                "suunto-brand",
                "polar-brand",
                "shokz-brand",
                "coros-brand",
            ],
            "queries": ["garmin", "padel", "tennis", "calcio", "basket", "nuoto", "hoka", "asics", "polar", "suunto", "coros", "fascia cardio", "shokz", "wahoo"],
        },
        "bshopzone": {
            "collections": [
                "scarpe-trail-running", "scarpe-trekking", "scarpe-arrampicata",
                "scarponi-sci", "caschi-sci", "sci-attacchi", "alpinismo", "running",
            ],
            "queries": ["la sportiva", "scarpa", "montura", "dynafit", "hoka"],
        },
        "all4cycling": {
            "collections": [
                "orologi-running", "orologi-gps-multisport", "smartwatch-e-fitness-tracker",
                "coros", "polar", "garmin", "wahoo", "bryton", "magene", "coospo",
                "igpsport", "assioma", "attrezzi-indoor-ciclismo",
            ],
            "queries": ["forerunner", "fenix", "fascia cardio", "hrm", "polar h10", "coros", "wahoo trackr", "garmin edge"],
        },
        "evolutionbikes": {
            "collections": [
                "orologi-sportivi", "fasce-cardio", "garmin",
                "ciclo-computer-gps-e-orologi", "sensori-ciclo-computer", "rulli",
            ],
            "queries": ["forerunner", "fenix", "fascia cardio", "hrm", "wahoo", "bryton", "magene", "polar"],
        },
        "athletic": {
            "collections": [
                "a3-corsa", "a4-corsa", "a2-corsa",
                "scarpe-trail-running-uomo", "scarpe-trail-running-donna",
                "brooks", "asics", "hoka", "saucony", "mizuno", "adidas",
            ],
            "queries": ["on running", "nike", "new balance", "asics novablast", "hoka clifton", "brooks ghost", "saucony endorphin"],
        },
        "animasportiva": {
            "collections": [
                "scarpe-running", "running-scarpe-road", "abbigliamento-running",
                "nuoto", "calcio-e-calcio-a-5", "padel",
                "trekking-e-montagna", "palestra-e-fitness",
            ],
            "queries": ["asics", "hoka", "nike", "adidas", "arena", "garmin", "salomon", "jordan"],
        },
        "pennenteoutdoor": {
            "collections": [
                "scarpe-running", "scarpe-trekking", "scarpe-arrampicata", "scarpe-da-avvicinam",
                "sci-alp-fondo-esc", "sci-e-pelli-1", "arrampicata", "alpinismo", "trekking",
                "la-sportiva", "scarpa", "hoka", "dynafit", "patagonia", "montura",
            ],
            "queries": ["salomon", "la sportiva", "scarpa", "garmin", "salewa", "black diamond"],
        },
        "space23": {
            "collections": [
                "basketball", "basketball-outlet", "nike-jordan",
                "running-and-training", "outlet-sneakers", "sneakers-sales",
            ],
            "queries": ["jordan", "hoka", "on running", "nike basketball", "asics", "new balance", "adidas"],
        },
        "promstore": {
            "collections": [
                "occhiali-ciclismo", "oakley", "fox-abbigliamento", "shimano",
                "abbigliamento-mtb", "strada", "mtb", "accessori",
            ],
            "queries": ["garmin", "castelli", "poc", "scarpe ciclismo", "casco mtb", "oakley", "shimano"],
        },
        "padelproshop": {
            "collections": [
                "palas-padel", "zapatillas-padel", "outlet-palas-padel",
                "bullpadel", "nox", "adidas", "ropa-padel",
            ],
            "queries": ["bullpadel vertex", "babolat viper", "head", "asics padel", "nox at10", "scarpe padel"],
        },
    }

    def __init__(self, db: Optional[Database] = None, fast_mode: bool = False):
        self.db = db or Database()
        self.normalizer = ProductNormalizer()
        self.current_session_id: Optional[str] = None
        self.fast_mode: bool = fast_mode
        self.cisalfa = CisalfaScraper()
        self.maxisport = MaxiSportScraper()
        self.misterrunning = MisterRunningScraper()
        self.nencini = NenciniSportScraper()
        self.top4running = Top4RunningScraper()
        self.runningwarehouse = RunningWarehouseScraper()
        self.deporvillage = DeporvillageScraper()
        self.alltricks = AlltricksScraper()
        self.decathlon = DecathlonScraper()
        self.sportler = SportlerScraper()
        self.nike = NikeScraper()
        self.adidas = AdidasScraper()
        self.puma = PumaScraper()
        self.tradeinn = TradeinnScraper()
        self.df_sport = DFSportScraper()
        self.sportit = SportITScraper()
        self.tennis_point = TennisPointScraper()
        self.basketballstore = BasketballStoreScraper()
        self.nonsolosport = NonSoloSportScraper()
        self.intersport = IntersportScraper()
        self.bshopzone = BshopzoneScraper()
        self.all4cycling = All4CyclingScraper()
        self.evolutionbikes = EvolutionBikesScraper()
        self.irun = IRunScraper()
        self.mistertennis = MisterTennisScraper()
        self.oliunid = OliunidScraper()
        self.athletic = AthleticScraper()
        self.animasportiva = AnimaSportivaScraper()
        self.pennenteoutdoor = PennenteOutdoorScraper()
        self.space23 = Space23Scraper()
        self.promstore = ProMStoreScraper()
        self.padelproshop = PadelPROShopScraper()

    @staticmethod
    def _bucket_cap(total_indexed: int, max_items: int, remaining_buckets: int) -> int:
        """Compute fair per-category/query budget with automatic redistribution of unused quota."""
        remaining = max(0, max_items - total_indexed)
        if remaining == 0:
            return 0
        if remaining_buckets <= 1:
            return remaining
        return max(4, math.ceil(remaining / remaining_buckets))

    def _flush_batch(self, batch: List[Dict[str, Any]]) -> int:
        """Helper to flush pending offers to DB in a single transaction."""
        if not batch:
            return 0
        count = self.db.upsert_offers_batch(batch)
        batch.clear()
        return count

    def _detect_category(self, title: str, url: Optional[str] = None, available_sizes: Optional[List[str]] = None) -> str:
        """Categorize product by title keywords + structured store URL using ProductNormalizer as single source of truth."""
        tl = (title or "").lower()
        art_type = ProductNormalizer.detect_article_type(title, url=url, available_sizes=available_sizes)
        if art_type == "non_sport":
            return "non_sport"
        if art_type in (
            "swim", "football_boots", "tennis", "basketball", "winter_sports",
            "gps_watch", "eyewear", "hydration", "nutrition", "cycling",
            "case", "mount", "strap", "pack", "sensor", "socks", "top", "pants", "jacket",
        ):
            return art_type
        if art_type == "racket":
            if any(w in tl for w in ["tennis", "pure drive", "pure aero", "blade ", "pro staff", "ezone", "vcore", "percept", "speed mp", "radical mp"]):
                return "tennis"
            return "padel"
        if art_type == "trainer":
            return "cycling"
        if any(w in tl for w in [
            "scarponi sci", "maschera sci", "casco sci", "attacchi sci", "snowboard",
            "rossignol", "nordica", "dalbello", "tecnica mach", "lange ", "head kore", "blizzard ",
        ]) or (
            "atomic " in tl and not any(c in tl for c in ["atomic pink", "atomic orange", "atomic red", "atomic green", "atomic teal", "atomic blue", "atomic purple"])
        ) or (
            "volkl" in tl and not any(t in tl for t in ["overgrip", "tennis", "corda", "grip"])
        ):
            return "winter_sports"
        is_juan_lebron_padel = any(w in tl for w in ["babolat", "juan lebron", "premura", "veron", "padel", "viper"])
        if not is_juan_lebron_padel and any(w in tl for w in [
            "basket", "basketball", "pallacanestro", "lebron", "curry", "luka ", "giannis",
            "kd ", "kobe ", "air jordan", "spalding", "molten", "canotta nba",
        ]):
            return "basketball"
        if any(w in tl for w in [
            "tennis", "terra battuta", "terra rossa", "gel-resolution", "gel resolution",
            "gel-challenger", "gel challenger", "solution speed", "court ff",
            "barricade", "nikecourt", "babolat pure", "wilson blade", "pro staff", "yonex ezone",
        ]) and "padel" not in tl:
            return "tennis"
        if any(w in tl for w in [
            "calcio", "calcetto", "futsal", "parastinchi", "guanti portiere", "mercurial", "predator", "phantom", "copa pure",
        ]):
            return "football_boots"
        is_bike_handlebar = "manubri" in tl and any(w in tl for w in ["ergo", "compact", "aero", "carbon", "alluminio", "mm", "strada", "gravel", "mtb", "bici", "vibe", "sostegno", "supporto"])
        if not is_bike_handlebar and any(w in tl for w in [
            "theragun", "hyperice", "massaggiante", "recupero", "loop band", "elastico", "elastici",
            "manubri", "kettlebell", "foam roller", "tappetino", "pesi", "corda saltare", "compex",
            "elettrostimolator", "normatec", "recoveryair", "jetboots", "reboots",
            "dropset", "metcon", "tribase", "nano"
        ]):
            return "fitness"
        if art_type == "shoes":
            if any(w in tl for w in [
                "trail", "speedcross", "peregrine", "mafate", "cascadia", "caldera", "trabuco",
                "fujitrail", "bushido", "mutant", "catamount", "ultra raptor", "wildhorse",
                "pegasus trail", "terrex agravic", "terrex speed", "sense ride", "lone peak",
                "speedgoat", "challenger atr", "stinson", "hierro", "norvan"
            ]):
                return "trail_running"
            if any(w in tl for w in [
                "trekking", "outdoor", "scarpon", "escursionismo", "puez", "salewa", "meindl",
                "tx4", "tx5", "lowa", "moab", "merrell", "mojito", "ribelle"
            ]):
                return "outdoor"
            if any(w in tl for w in [
                "running", "corsa", "maratona", "pegasus", "vomero", "streakfly", "vaporfly", "alphafly",
                "zoom fly", "invincible", "nimbus", "cumulus", "novablast", "kayano", "superblast",
                "metaspeed", "clifton", "bondi", "mach ", "rincon", "ghost", "glycerin", "adizero",
                "endorphin", "triumph", "deviate", "velocity nitro", "cloudmonster", "cloudsurfer",
                "fresh foam", "fuelcell", "1080",
            ]):
                return "running_shoes"
            return "shoes"
        return art_type or "gear"

    def crawl_cisalfa(self, max_items: int = 500) -> int:
        """Crawl Cisalfa multi-department sports catalog with deep pagination."""
        start_time = time.time()
        logger.info(f"[Cisalfa] Starting catalog crawl (target: {max_items} items)...")
        base_cat_urls = [
            "https://www.cisalfasport.it/it-it/sport/running/scarpe/",
            "https://www.cisalfasport.it/it-it/sport/running/trail-running/",
            "https://www.cisalfasport.it/it-it/sport/running/abbigliamento/",
            "https://www.cisalfasport.it/it-it/sport/running/accessori-e-zaini/",
            "https://www.cisalfasport.it/it-it/sport/outdoor/scarpe/",
            "https://www.cisalfasport.it/it-it/sport/tennis/racchette/",
            "https://www.cisalfasport.it/it-it/sport/tennis/padel/",
            "https://www.cisalfasport.it/it-it/sport/tennis/scarpe/",
            "https://www.cisalfasport.it/it-it/sport/ciclismo/",
            "https://www.cisalfasport.it/it-it/sport/fitness/scarpe/",
            "https://www.cisalfasport.it/it-it/sport/calcio/scarpe-calcio-e-calcetto/",
            "https://www.cisalfasport.it/it-it/sport/altri-sport/basket/",
            "https://www.cisalfasport.it/it-it/sport/sci/",
            "https://www.cisalfasport.it/it-it/sport/altri-sport/piscina/",
            "https://www.cisalfasport.it/it-it/sport/running/elettronica/",
            "https://www.cisalfasport.it/it-it/sport/ciclismo/elettronica/",
            "https://www.cisalfasport.it/it-it/sport/fitness/elettronica/",
            "https://www.cisalfasport.it/it-it/sport/outdoor/elettronica/",
        ]
        page_size = 36
        total_indexed = 0
        seen_urls = set()
        batch: List[Dict[str, Any]] = []

        for cat_idx, base_cat_url in enumerate(base_cat_urls):
            if total_indexed >= max_items:
                break
            cat_cap = self._bucket_cap(total_indexed, max_items, len(base_cat_urls) - cat_idx)
            cat_indexed = 0
            offset = 0
            empty_pages = 0
            while total_indexed < max_items and cat_indexed < cat_cap:
                url = f"{base_cat_url}?start={offset}&sz={page_size}"
                html = self.cisalfa._fetch_html(url)
                if not html:
                    break

                soup = BeautifulSoup(html, "html.parser")
                tiles = soup.select(".product-tile")
                if not tiles:
                    empty_pages += 1
                    if empty_pages >= 2:
                        break
                    offset += page_size
                    continue

                empty_pages = 0
                items_in_page = 0
                for tile in tiles:
                    try:
                        title_el = tile.select_one(".cc-tile__title, .product-tile-title, [itemprop='name']")
                        link_el = tile.select_one("a.cc-tile__url-absolute, a.link")
                        if not title_el or not link_el or not link_el.get("href"):
                            continue

                        title = title_el.get_text(strip=True)
                        raw_href = link_el["href"]
                        product_url = urllib.parse.urljoin(self.cisalfa.base_url, raw_href)
                        if product_url in seen_urls:
                            continue
                        seen_urls.add(product_url)

                        # Price
                        price = None
                        sales_val = tile.select_one(".sales .value[content], .sales [content]")
                        if sales_val and sales_val.get("content"):
                            price = self.cisalfa.parse_price(sales_val["content"])
                        if not price:
                            p_text = tile.select_one(".sales, .price")
                            price = self.cisalfa.parse_price(p_text.get_text()) if p_text else None
                        if not price:
                            continue

                        # Original price
                        orig_price = None
                        s_val = tile.select_one("s.value[content], .strike .value[content]")
                        if s_val and s_val.get("content"):
                            orig_price = self.cisalfa.parse_price(s_val["content"])

                        # Image
                        img_el = tile.select_one("img")
                        img_url = (img_el.get("src") or img_el.get("data-src")) if img_el else None

                        brand = self.normalizer.extract_brand(title, url=product_url)

                        pid_el = tile.select_one("[data-itemid]")
                        pid = pid_el["data-itemid"] if pid_el and pid_el.get("data-itemid") else None
                        pdp = {} if self.fast_mode else self.cisalfa.fetch_pdp_details(product_url, title=title)
                        gallery = pdp.get("gallery_images") or ([img_url] if img_url else [])
                        if img_url and img_url not in gallery:
                            gallery.insert(0, img_url)

                        offer = Offer(
                            store_id=self.cisalfa.store_id,
                            store_name=self.cisalfa.store_name,
                            product_id=pid,
                            title=title,
                            brand=brand,
                            price=price,
                            original_price=orig_price,
                            url=product_url,
                            image_url=img_url or (gallery[0] if gallery else None),
                            gallery_images=gallery[:8],
                            available_sizes=pdp.get("sizes") or [],
                            in_stock=True if pdp.get("in_stock") is None else bool(pdp["in_stock"]),
                        )

                        cluster_key = self.normalizer.extract_cluster_key(offer)
                        canonical_base, _ = self.normalizer.clean_title(offer.title)
                        gender = self.normalizer.extract_gender(offer.title, offer.url)
                        canonical = f"{brand} {canonical_base.title()}" if brand and brand.lower() not in canonical_base.lower() else canonical_base.title()
                        category = self._detect_category(offer.title, url=offer.url)

                        batch.append({
                            "cluster_key": cluster_key,
                            "canonical_name": canonical,
                            "brand": brand,
                            "category": category,
                            "gender": gender,
                            "offer": offer
                        })

                        total_indexed += 1
                        cat_indexed += 1
                        items_in_page += 1
                        if len(batch) >= self.BATCH_SIZE:
                            self._flush_batch(batch)

                        if total_indexed >= max_items or cat_indexed >= cat_cap:
                            break
                    except Exception as e:
                        logger.debug(f"[Cisalfa] Item parse error: {e}")
                        continue

                if items_in_page == 0:
                    break

                offset += page_size
                time.sleep(0.2)

        self._flush_batch(batch)
        duration = time.time() - start_time
        self.db.record_crawl_log("cisalfa", "catalog", total_indexed, duration, session_id=self.current_session_id)
        logger.info(f"[Cisalfa] Indexed {total_indexed} products in {round(duration, 1)}s.")
        return total_indexed

    def crawl_maxisport(self, max_items: int = 500) -> int:
        """Crawl Maxi Sport multi-department sports catalog with pagination."""
        start_time = time.time()
        logger.info(f"[Maxi Sport] Starting catalog crawl (target: {max_items} items)...")
        base_cat_urls = [
            "https://www.maxisport.com/running-scarpe-maxi-promo/",
            "https://www.maxisport.com/sport-running-scarpe/",
            "https://www.maxisport.com/sport-montagna-scarpe/",
            "https://www.maxisport.com/sport-padel-racchette/",
            "https://www.maxisport.com/sport-padel-scarpe/",
            "https://www.maxisport.com/sport-tennis-scarpe/",
            "https://www.maxisport.com/scarpe-sneaker",
            "https://www.maxisport.com/reparto-maxipromo-scarpe/",
            "https://www.maxisport.com/ciclismo/",
            "https://www.maxisport.com/garmin/",
            "https://www.maxisport.com/suunto/",
            "https://www.maxisport.com/sport-running-accessori/",
        ]
        total_indexed = 0
        seen_urls = set()
        batch: List[Dict[str, Any]] = []

        for cat_idx, base_cat_url in enumerate(base_cat_urls):
            if total_indexed >= max_items:
                break
            cat_cap = self._bucket_cap(total_indexed, max_items, len(base_cat_urls) - cat_idx)
            cat_indexed = 0
            page = 1
            while total_indexed < max_items and cat_indexed < cat_cap:
                url = f"{base_cat_url}?p={page}"
                html = self.maxisport._fetch_html(url)
                if not html:
                    break

                soup = BeautifulSoup(html, "html.parser")
                items = soup.select(".item.product.product-item")
                if not items:
                    break

                items_in_page = 0
                for item in items:
                    try:
                        link_el = item.select_one("a.product-item-link")
                        if not link_el or not link_el.get("href"):
                            continue

                        title = link_el.get_text(strip=True)
                        product_url = link_el["href"]
                        if product_url in seen_urls:
                            continue
                        seen_urls.add(product_url)

                        # Price
                        price = None
                        p_wrap = item.select_one("[data-price-type='finalPrice']")
                        if p_wrap and p_wrap.has_attr("data-price-amount"):
                            price = self.maxisport.parse_price(p_wrap["data-price-amount"])
                        if not price:
                            continue

                        orig_price = None
                        o_wrap = item.select_one("[data-price-type='oldPrice']")
                        if o_wrap and o_wrap.has_attr("data-price-amount"):
                            orig_price = self.maxisport.parse_price(o_wrap["data-price-amount"])

                        img_el = item.select_one("img.product-image-photo, img")
                        img_url = (img_el.get("src") or img_el.get("data-src")) if img_el else None

                        brand = self.normalizer.extract_brand(title, url=product_url)

                        pid_el = item.select_one("[data-product-id]")
                        pid = pid_el["data-product-id"] if pid_el and pid_el.get("data-product-id") else None
                        pdp = {} if self.fast_mode else self.maxisport.fetch_pdp_details(product_url, title=title)
                        gallery = pdp.get("gallery_images") or ([img_url] if img_url else [])
                        if img_url and img_url not in gallery:
                            gallery.insert(0, img_url)

                        offer = Offer(
                            store_id=self.maxisport.store_id,
                            store_name=self.maxisport.store_name,
                            product_id=pid,
                            title=title,
                            brand=brand,
                            price=price,
                            original_price=orig_price,
                            url=product_url,
                            image_url=img_url or (gallery[0] if gallery else None),
                            gallery_images=gallery[:8],
                            available_sizes=pdp.get("sizes") or [],
                            in_stock=True if pdp.get("in_stock") is None else bool(pdp["in_stock"]),
                        )

                        cluster_key = self.normalizer.extract_cluster_key(offer)
                        canonical_base, _ = self.normalizer.clean_title(offer.title)
                        gender = self.normalizer.extract_gender(offer.title, offer.url)
                        canonical = f"{brand} {canonical_base.title()}" if brand and brand.lower() not in canonical_base.lower() else canonical_base.title()
                        category = self._detect_category(offer.title, url=offer.url)

                        batch.append({
                            "cluster_key": cluster_key,
                            "canonical_name": canonical,
                            "brand": brand,
                            "category": category,
                            "gender": gender,
                            "offer": offer
                        })

                        total_indexed += 1
                        cat_indexed += 1
                        items_in_page += 1
                        if len(batch) >= self.BATCH_SIZE:
                            self._flush_batch(batch)

                        if total_indexed >= max_items or cat_indexed >= cat_cap:
                            break
                    except Exception:
                        continue

                if items_in_page == 0:
                    break

                page += 1
                time.sleep(0.2)

        self._flush_batch(batch)
        duration = time.time() - start_time
        self.db.record_crawl_log("maxisport", "catalog", total_indexed, duration, session_id=self.current_session_id)
        logger.info(f"[Maxi Sport] Indexed {total_indexed} products in {round(duration, 1)}s.")
        return total_indexed

    def crawl_misterrunning(self, max_items: int = 500) -> int:
        """Crawl Mister Running via Clerk API with full pagination across sports gear categories."""
        start_time = time.time()
        logger.info(f"[Mister Running] Starting catalog crawl (target: {max_items} items)...")
        import json
        batch_size = 50
        total_indexed = 0
        seen_urls = set()
        batch: List[Dict[str, Any]] = []
        queries = [
            "running", "scarpe", "trail", "trekking", "outdoor", "gore-tex",
            "abbigliamento", "maglia termica", "shorts", "giacca antivento",
            "garmin", "forerunner", "fenix", "polar", "coros", "suunto", "fascia cardio", "hrm", "cardiofrequenzimetro", "shokz", "zaino idratazione",
            "asics", "hoka", "nike", "adidas", "salomon", "saucony", "on running", "brooks"
        ]

        for q_idx, q in enumerate(queries):
            if total_indexed >= max_items:
                break
            q_cap = self._bucket_cap(total_indexed, max_items, len(queries) - q_idx)
            q_indexed = 0
            offset = 0
            while total_indexed < max_items and q_indexed < q_cap:
                params = {
                    "key": self.misterrunning.clerk_key,
                    "query": q,
                    "limit": batch_size,
                    "offset": offset,
                    "attributes": json.dumps(["name", "price", "list_price", "image", "url", "brand", "id", "sizes"])
                }
                data = self.misterrunning._fetch_json(self.misterrunning.api_url, params=params)
                if not data or not isinstance(data, dict):
                    break

                products = data.get("product_data", [])
                if not products:
                    break

                added_in_page = 0
                for p in products:
                    try:
                        name = p.get("name")
                        price = self.misterrunning.parse_price(p.get("price"))
                        url = p.get("url")
                        if not name or not price or not url or url in seen_urls:
                            continue
                        seen_urls.add(url)

                        orig_price = self.misterrunning.parse_price(p.get("list_price"))
                        if orig_price and orig_price <= price:
                            orig_price = None
                        brand = self.normalizer.extract_brand(name, p.get("brand"), url=url)
                        image = p.get("image")
                        pid = str(p.get("id")) if p.get("id") else None

                        raw_sizes = p.get("sizes", [])
                        gender = self.normalizer.extract_gender(name, url)
                        category = self._detect_category(name, url=url)
                        sizes = normalize_sizes(raw_sizes, gender=gender, category=category)

                        offer = Offer(
                            store_id=self.misterrunning.store_id,
                            store_name=self.misterrunning.store_name,
                            product_id=pid,
                            title=name,
                            brand=brand,
                            price=price,
                            original_price=orig_price,
                            url=url,
                            image_url=image,
                            available_sizes=sizes,
                            in_stock=True
                        )

                        cluster_key = self.normalizer.extract_cluster_key(offer)
                        canonical_base, _ = self.normalizer.clean_title(offer.title)
                        gender = self.normalizer.extract_gender(offer.title, offer.url)
                        canonical = f"{brand} {canonical_base.title()}" if brand and brand.lower() not in canonical_base.lower() else canonical_base.title()
                        category = self._detect_category(offer.title, url=offer.url)

                        batch.append({
                            "cluster_key": cluster_key,
                            "canonical_name": canonical,
                            "brand": brand,
                            "category": category,
                            "gender": gender,
                            "offer": offer
                        })

                        total_indexed += 1
                        q_indexed += 1
                        added_in_page += 1
                        if len(batch) >= self.BATCH_SIZE:
                            self._flush_batch(batch)

                        if total_indexed >= max_items or q_indexed >= q_cap:
                            break
                    except Exception:
                        continue

                if added_in_page == 0:
                    break

                offset += batch_size
                time.sleep(0.1)

        self._flush_batch(batch)
        duration = time.time() - start_time
        self.db.record_crawl_log("misterrunning", "catalog", total_indexed, duration, session_id=self.current_session_id)
        logger.info(f"[Mister Running] Indexed {total_indexed} products in {round(duration, 1)}s.")
        return total_indexed

    def crawl_nencini(self, max_items: int = 500) -> int:
        """Crawl Nencini Sport via Doofinder Cloud API (WAF-immune, full sizes) with HTML fallback."""
        start_time = time.time()
        logger.info(f"[Nencini Sport] Starting catalog crawl (target: {max_items} items)...")
        total_indexed = 0
        seen_urls = set()
        batch: List[Dict[str, Any]] = []

        # 1. Primary path: Doofinder Cloud API (returns prices, discounts, images & in-stock sizes directly)
        doofinder_queries = [
            "scarpe running", "trail running", "abbigliamento running",
            "garmin", "polar", "suunto", "coros", "fascia cardio", "hrm", "orologio gps", "shokz", "wahoo",
            "padel", "racchetta padel", "tennis", "scarpe tennis",
            "scarpe calcio", "calcetto", "basket", "sci", "scarponi sci",
            "nuoto", "ciclismo", "trekking", "hoka", "asics", "salomon", "nike",
        ]
        for q_idx, q in enumerate(doofinder_queries):
            if total_indexed >= max_items:
                break
            q_cap = self._bucket_cap(total_indexed, max_items, len(doofinder_queries) - q_idx)
            q_indexed = 0
            page = 1
            while total_indexed < max_items and q_indexed < q_cap and page <= 10:
                offers = self.nencini.fetch_doofinder_page(q, rpp=min(100, q_cap - q_indexed + 10), page=page)
                if not offers:
                    break
                added_in_page = 0
                for offer in offers:
                    if not offer.url or offer.url in seen_urls:
                        continue
                    seen_urls.add(offer.url)
                    brand = self.normalizer.extract_brand(offer.title, offer.brand, url=offer.url)
                    offer.brand = brand
                    category = self._detect_category(offer.title, url=offer.url)
                    if category == "non_sport":
                        continue
                    cluster_key = self.normalizer.extract_cluster_key(offer)
                    canonical_base, _ = self.normalizer.clean_title(offer.title)
                    gender = self.normalizer.extract_gender(offer.title, offer.url)
                    canonical = f"{brand} {canonical_base.title()}" if brand and brand.lower() not in canonical_base.lower() else canonical_base.title()

                    batch.append({
                        "cluster_key": cluster_key,
                        "canonical_name": canonical,
                        "brand": brand,
                        "category": category,
                        "gender": gender,
                        "offer": offer,
                    })
                    total_indexed += 1
                    q_indexed += 1
                    added_in_page += 1
                    if len(batch) >= self.BATCH_SIZE:
                        self._flush_batch(batch)
                    if total_indexed >= max_items or q_indexed >= q_cap:
                        break
                if added_in_page == 0:
                    break
                page += 1
                time.sleep(0.1)

        # 2. Fallback to HTML category scraping only if Doofinder yielded zero items
        if total_indexed == 0:
            self.nencini._ensure_session()
            base_cat_urls = [
                "https://www.nencinisport.it/it/sport/running/scarpe/",
                "https://www.nencinisport.it/it/sport/running/abbigliamento/",
                "https://www.nencinisport.it/it/sport/running/accessori/",
                "https://www.nencinisport.it/it/sport/trail-running/",
                "https://www.nencinisport.it/it/sport/ciclismo/",
                "https://www.nencinisport.it/it/sport/padel/",
                "https://www.nencinisport.it/it/sport/tennis/",
                "https://www.nencinisport.it/it/sport/calcio-calcetto/",
                "https://www.nencinisport.it/it/sport/basket/",
                "https://www.nencinisport.it/it/sport/sci/",
                "https://www.nencinisport.it/it/sport/nuoto/",
                "https://www.nencinisport.it/it/scarpe/"
            ]
            for cat_idx, base_cat_url in enumerate(base_cat_urls):
                if total_indexed >= max_items:
                    break
                cat_cap = self._bucket_cap(total_indexed, max_items, len(base_cat_urls) - cat_idx)
                cat_indexed = 0
                page = 1
                while total_indexed < max_items and cat_indexed < cat_cap:
                    url = f"{base_cat_url}?page={page}"
                    html = self.nencini._fetch_html(url)
                    if not html:
                        break

                    soup = BeautifulSoup(html, "html.parser")
                    cards = soup.select(".product-card")
                    if not cards:
                        break

                    items_in_page = 0
                    for card in cards:
                        try:
                            link_el = card.select_one("a.card-img-link") or card.select_one(".product-title a")
                            if not link_el or not link_el.get("href"):
                                continue

                            raw_href = link_el["href"]
                            product_url = urllib.parse.urljoin(self.nencini.base_url, raw_href)
                            if product_url in seen_urls:
                                continue
                            seen_urls.add(product_url)

                            title = None
                            if link_el.has_attr("data-gtmname"):
                                title = link_el["data-gtmname"].strip()
                            if not title:
                                t_el = card.select_one(".product-title a, .product-title")
                                title = t_el.get_text(strip=True) if t_el else None

                            price = None
                            if link_el.has_attr("data-gtmprice"):
                                price = self.nencini.parse_price(link_el["data-gtmprice"])
                            if not price:
                                p_el = card.select_one(".price, .current-price")
                                price = self.nencini.parse_price(p_el.get_text()) if p_el else None

                            if not title or not price:
                                continue

                            orig_price = None
                            old_p_el = card.select_one(".old-price, .regular-price")
                            if old_p_el:
                                orig_price = self.nencini.parse_price(old_p_el.get_text())

                            brand = None
                            if link_el.has_attr("data-gtmbrand"):
                                brand = link_el["data-gtmbrand"].strip()
                            brand = self.normalizer.extract_brand(title, brand)

                            img_el = card.select_one("img.img-fluid, img")
                            img_url = (img_el.get("src") or img_el.get("data-src")) if img_el else None

                            pid = None
                            if link_el.has_attr("data-gtmid"):
                                pid = str(link_el["data-gtmid"])
                            if self.fast_mode:
                                pdp = {}
                            else:
                                time.sleep(0.12)
                                pdp = self.nencini.fetch_pdp_details(product_url, title=title)
                            gallery = pdp.get("gallery_images") or ([img_url] if img_url else [])
                            if img_url and img_url not in gallery:
                                gallery.insert(0, img_url)

                            offer = Offer(
                                store_id=self.nencini.store_id,
                                store_name=self.nencini.store_name,
                                product_id=pid,
                                title=title,
                                brand=brand,
                                price=price,
                                original_price=orig_price,
                                url=product_url,
                                image_url=img_url or (gallery[0] if gallery else None),
                                gallery_images=gallery[:8],
                                available_sizes=pdp.get("sizes") or [],
                                in_stock=True if pdp.get("in_stock") is None else bool(pdp["in_stock"]),
                            )

                            cluster_key = self.normalizer.extract_cluster_key(offer)
                            canonical_base, _ = self.normalizer.clean_title(offer.title)
                            gender = self.normalizer.extract_gender(offer.title, offer.url)
                            canonical = f"{brand} {canonical_base.title()}" if brand and brand.lower() not in canonical_base.lower() else canonical_base.title()
                            category = self._detect_category(offer.title, url=offer.url)

                            batch.append({
                                "cluster_key": cluster_key,
                                "canonical_name": canonical,
                                "brand": brand,
                                "category": category,
                                "gender": gender,
                                "offer": offer
                            })

                            total_indexed += 1
                            cat_indexed += 1
                            items_in_page += 1
                            if len(batch) >= self.BATCH_SIZE:
                                self._flush_batch(batch)

                            if total_indexed >= max_items or cat_indexed >= cat_cap:
                                break
                        except Exception:
                            continue

                    if items_in_page == 0:
                        break

                    page += 1
                    time.sleep(0.2)

        self._flush_batch(batch)
        duration = time.time() - start_time
        self.db.record_crawl_log("nencini", "catalog", total_indexed, duration, session_id=self.current_session_id)
        logger.info(f"[Nencini Sport] Indexed {total_indexed} products in {round(duration, 1)}s.")
        return total_indexed

    def crawl_top4running(self, max_items: int = 500) -> int:
        """Crawl Top4Running catalog via Luigi's Box API with pagination."""
        start_time = time.time()
        logger.info(f"[Top4Running] Starting catalog crawl (target: {max_items} items)...")
        total_indexed = 0
        seen_urls = set()
        batch: List[Dict[str, Any]] = []
        queries = [
            "running", "scarpe", "trail", "trekking", "gore-tex", "maratona", "abbigliamento",
            "nike", "asics", "adidas", "hoka", "salomon", "saucony", "on running",
            "brooks", "puma", "garmin", "forerunner", "polar", "coros", "suunto",
            "fascia cardio", "cardiofrequenzimetro", "shokz", "zaino", "maglia termica"
        ]

        for q_idx, q in enumerate(queries):
            if total_indexed >= max_items:
                break
            q_cap = self._bucket_cap(total_indexed, max_items, len(queries) - q_idx)
            q_indexed = 0
            page = 1
            while total_indexed < max_items and q_indexed < q_cap:
                params = {
                    "tracker_id": self.top4running.tracker_id,
                    "q": q,
                    "size": 50,
                    "page": page
                }
                data = self.top4running._fetch_json(self.top4running.api_url, params=params)
                if not data or not isinstance(data, dict):
                    break

                hits = data.get("results", {}).get("hits", [])
                if not hits:
                    break

                hits_found = 0
                for h in hits:
                    if h.get("type") != "item":
                        continue
                    attrs = h.get("attributes", {})
                    avail = attrs.get("availability")
                    if avail is not None and str(avail).strip().lower() in {"0", "false", "out_of_stock"}:
                        continue
                    title = attrs.get("title")
                    price = self.top4running.parse_price(attrs.get("price_amount"))
                    product_url, pid = self.top4running.extract_canonical_url_and_id(h)
                    if not title or not price or price <= 0 or not product_url:
                        continue

                    brand_raw = attrs.get("brand")
                    brand = brand_raw[0] if isinstance(brand_raw, list) and brand_raw else (brand_raw if isinstance(brand_raw, str) else None)
                    brand = self.normalizer.extract_brand(title, brand)

                    full_title = f"{brand} {title}" if brand and not title.lower().startswith(brand.lower()) else title
                    orig_price = self.top4running.parse_price(attrs.get("price_old_amount"))
                    if orig_price and orig_price <= price:
                        orig_price = None
                    img_url = attrs.get("image_link")
                    if product_url in seen_urls:
                        continue
                    seen_urls.add(product_url)
                    raw_sizes = attrs.get("sizes_eu") or attrs.get("sizes_default") or attrs.get("Size") or []
                    gender = self.normalizer.extract_gender(full_title, product_url)
                    category = self._detect_category(full_title)
                    sizes = normalize_sizes(raw_sizes, gender=gender, category=category)

                    offer = Offer(
                        store_id=self.top4running.store_id,
                        store_name=self.top4running.store_name,
                        product_id=pid,
                        title=full_title,
                        brand=brand,
                        price=price,
                        original_price=orig_price,
                        url=product_url,
                        image_url=img_url,
                        available_sizes=sizes,
                        in_stock=True
                    )

                    cluster_key = self.normalizer.extract_cluster_key(offer)
                    canonical_base, _ = self.normalizer.clean_title(offer.title)
                    canonical = f"{brand} {canonical_base.title()}" if brand and brand.lower() not in canonical_base.lower() else canonical_base.title()

                    batch.append({
                        "cluster_key": cluster_key,
                        "canonical_name": canonical,
                        "brand": brand,
                        "category": category,
                        "gender": gender,
                        "offer": offer
                    })

                    total_indexed += 1
                    q_indexed += 1
                    hits_found += 1
                    if len(batch) >= self.BATCH_SIZE:
                        self._flush_batch(batch)

                    if total_indexed >= max_items or q_indexed >= q_cap:
                        break

                if hits_found == 0:
                    break

                page += 1
                time.sleep(0.1)

        self._flush_batch(batch)
        duration = time.time() - start_time
        self.db.record_crawl_log("top4running", "catalog", total_indexed, duration, session_id=self.current_session_id)
        logger.info(f"[Top4Running] Indexed {total_indexed} products in {round(duration, 1)}s.")
        return total_indexed

    def crawl_runningwarehouse(self, max_items: int = 500) -> int:
        """Crawl Running Warehouse Europe catalog across all departments."""
        start_time = time.time()
        logger.info(f"[Running Warehouse] Starting catalog crawl (target: {max_items} items)...")
        total_indexed = 0
        seen_urls = set()
        batch: List[Dict[str, Any]] = []
        cat_urls = [
            "https://www.runningwarehouse.eu/catpage-RWMRSSALE-IT.html",
            "https://www.runningwarehouse.eu/catpage-RWWRSSALE-IT.html",
            "https://www.runningwarehouse.eu/catpage-RWMRASALE-IT.html",
            "https://www.runningwarehouse.eu/catpage-RWWRASALE-IT.html",
            "https://www.runningwarehouse.eu/catpage-RMSNEU-IT.html",
            "https://www.runningwarehouse.eu/catpage-RMSSTAB-IT.html",
            "https://www.runningwarehouse.eu/catpage-TRAILSHPP.html",
            "https://www.runningwarehouse.eu/catpage-NEWMRUNAPP-IT.html",
            "https://www.runningwarehouse.eu/catpage-RWACCBAGS-IT.html",
            "https://www.runningwarehouse.eu/catpage-RWACCELEC-IT.html",
            "https://www.runningwarehouse.eu/catpage-RWACCNUTR-IT.html",
        ]

        for cat_idx, cat_url in enumerate(cat_urls):
            if total_indexed >= max_items:
                break
            cat_cap = self._bucket_cap(total_indexed, max_items, len(cat_urls) - cat_idx)
            cat_indexed = 0
            html = self.runningwarehouse._fetch_html(cat_url)
            if not html:
                continue

            soup = BeautifulSoup(html, "html.parser")
            cells = soup.select(".cattable-wrap-cell")

            for cell in cells:
                try:
                    link_el = cell.select_one("a.cattable-wrap-cell-info, a.cattable-wrap-cell-imgwrap-inner, a")
                    if not link_el or not link_el.get("href"):
                        continue

                    name_el = cell.select_one(".cattable-wrap-cell-info-name")
                    title = (
                        cell.get("data-gtm_impression_name")
                        or (name_el.get_text(strip=True) if name_el else None)
                        or link_el.get_text(strip=True)
                    )
                    if not title:
                        continue

                    raw_href = link_el["href"]
                    product_url = urllib.parse.urljoin(self.runningwarehouse.base_url, raw_href)
                    if product_url in seen_urls:
                        continue
                    seen_urls.add(product_url)

                    # Prices
                    price = self.runningwarehouse.parse_price(cell.get("data-gtm_impression_price"))
                    price_wrap = cell.select_one(".cattable-wrap-cell-info-price")
                    if not price and price_wrap:
                        first_span = price_wrap.find("span")
                        p_text = first_span.get_text(strip=True) if first_span else price_wrap.get_text()
                        price = self.runningwarehouse.parse_price(p_text)
                    if not price:
                        continue

                    orig_price = None
                    if price_wrap:
                        strike_el = price_wrap.select_one("span.is-crossout, span.strike, strike, del")
                        if strike_el:
                            orig_price = self.runningwarehouse.parse_price(strike_el.get_text())

                    brand = self.normalizer.extract_brand(title, cell.get("data-gtm_impression_brand"))
                    pid = cell.get("data-code")
                    if not pid and "descpage-" in product_url:
                        pid = product_url.split("descpage-")[-1].split(".")[0]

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

                    # Only keep verified card image (never fabricate guessing -2/-3/-4.jpg 404s)
                    gallery_urls = [img_url] if img_url else []

                    if self.fast_mode:
                        sizes = []
                    else:
                        time.sleep(0.3)
                        pdp = self.runningwarehouse.fetch_pdp_details(product_url, title=title)
                        sizes = pdp.get("sizes") or []
                        if pdp.get("gallery_images"):
                            merged_g = list(pdp["gallery_images"])
                            if img_url and img_url not in merged_g:
                                merged_g.insert(0, img_url)
                            gallery_urls = merged_g[:8]

                    offer = Offer(
                        store_id=self.runningwarehouse.store_id,
                        store_name=self.runningwarehouse.store_name,
                        product_id=pid,
                        title=title,
                        brand=brand,
                        price=price,
                        original_price=orig_price,
                        url=product_url,
                        image_url=img_url,
                        gallery_images=gallery_urls,
                        available_sizes=sizes,
                        in_stock=True
                    )

                    cluster_key = self.normalizer.extract_cluster_key(offer)
                    canonical_base, _ = self.normalizer.clean_title(offer.title)
                    gender = self.normalizer.extract_gender(offer.title, offer.url)
                    canonical = f"{brand} {canonical_base.title()}" if brand and brand.lower() not in canonical_base.lower() else canonical_base.title()
                    category = self._detect_category(offer.title)

                    batch.append({
                        "cluster_key": cluster_key,
                        "canonical_name": canonical,
                        "brand": brand,
                        "category": category,
                        "gender": gender,
                        "offer": offer
                    })

                    total_indexed += 1
                    cat_indexed += 1
                    if len(batch) >= self.BATCH_SIZE:
                        self._flush_batch(batch)

                    if total_indexed >= max_items or cat_indexed >= cat_cap:
                        break
                except Exception:
                    continue

        self._flush_batch(batch)
        duration = time.time() - start_time
        self.db.record_crawl_log("runningwarehouse", "catalog", total_indexed, duration, session_id=self.current_session_id)
        logger.info(f"[Running Warehouse] Indexed {total_indexed} products in {round(duration, 1)}s.")
        return total_indexed

    def crawl_deporvillage(self, max_items: int = 500) -> int:
        """Crawl Deporvillage catalog via Algolia API with pagination across products."""
        start_time = time.time()
        logger.info(f"[Deporvillage] Starting catalog crawl (target: {max_items} items)...")
        total_indexed = 0
        seen_urls = set()
        batch: List[Dict[str, Any]] = []

        url = f"https://{self.deporvillage.app_id}-dsn.algolia.net/1/indexes/{self.deporvillage.index_name}/query"
        headers = {
            "x-algolia-application-id": self.deporvillage.app_id,
            "x-algolia-api-key": self.deporvillage.api_key,
            "Content-Type": "application/json"
        }

        # Query all items via empty string + category queries for deep coverage
        queries = [
            "", "running", "trail running", "trekking", "outdoor", "giacca gore-tex",
            "garmin", "polar", "suunto", "coros", "fascia cardio", "hrm", "cardiofrequenzimetro", "wahoo", "amazfit", "ciclocomputer",
            "hoka", "asics", "salomon", "zaino idratazione",
            "maglia termica", "shorts running",
            "calcio", "tennis", "basket", "sci", "scarponi sci", "nuoto", "enervit", "maurten"
        ]

        for q_idx, q in enumerate(queries):
            if total_indexed >= max_items:
                break
            q_cap = self._bucket_cap(total_indexed, max_items, len(queries) - q_idx)
            q_indexed = 0
            page = 0
            while total_indexed < max_items and q_indexed < q_cap:
                payload = {
                    "query": q,
                    "hitsPerPage": 100,
                    "page": page
                }
                try:
                    resp = self.deporvillage.session.post(
                        url,
                        headers=headers,
                        json=payload,
                        impersonate="chrome",
                        timeout=self.deporvillage.timeout
                    )
                    if resp.status_code != 200:
                        break
                    data = resp.json()
                except Exception as e:
                    logger.error(f"[Deporvillage] Algolia error: {e}")
                    break

                hits = data.get("hits", [])
                if not hits:
                    break

                added_in_page = 0
                for h in hits:
                    title = h.get("title") or h.get("name")
                    url_str = h.get("url")
                    price_info = h.get("price")

                    if isinstance(price_info, dict):
                        raw_price = price_info.get("price")
                        pvp = self.deporvillage.parse_price(price_info.get("pvp"))
                    else:
                        raw_price = price_info
                        pvp = None

                    price = self.deporvillage.parse_price(raw_price)
                    if not title or not price or not url_str or url_str in seen_urls:
                        continue
                    seen_urls.add(url_str)

                    # Brand
                    brand_info = h.get("brand")
                    brand = brand_info.get("name") if isinstance(brand_info, dict) else (brand_info if isinstance(brand_info, str) else None)
                    brand = self.normalizer.extract_brand(title, brand)

                    full_title = f"{brand} {title}" if brand and not title.lower().startswith(brand.lower()) else title
                    orig_price = pvp if (pvp and pvp > price) else None

                    # Images & Gallery
                    gallery_data = h.get("gallery") or {}
                    images = gallery_data.get("images", []) if isinstance(gallery_data, dict) else (h.get("images") or [])
                    if not isinstance(images, list):
                        images = []

                    gallery_urls = [
                        f"https://cdn.deporvillage.com/cdn-cgi/image/h=500,w=400,f=auto,q=75,fit=contain,background=white/product-vertical/{img_name}"
                        for img_name in images if img_name
                    ]
                    img_url = gallery_urls[0] if gallery_urls else (h.get("image") or h.get("image_url"))

                    # Strictly in-stock sizes (filter variants[].items by stockLabel != NO_STOCK)
                    raw_sizes_list: List[str] = []
                    variants_raw = h.get("variants") or []
                    saw_variant_items = False
                    in_stock_hit = True
                    if isinstance(variants_raw, list) and variants_raw:
                        in_stock_vars: List[str] = []
                        for vgrp in variants_raw:
                            if not isinstance(vgrp, dict):
                                continue
                            for vit in (vgrp.get("items") or []):
                                if not isinstance(vit, dict):
                                    continue
                                saw_variant_items = True
                                if str(vit.get("stockLabel") or "").upper() != "NO_STOCK":
                                    vname = str(vit.get("name") or "").strip()
                                    if vname:
                                        in_stock_vars.append(vname)
                        if saw_variant_items:
                            if not in_stock_vars:
                                in_stock_hit = False
                            raw_sizes_list = in_stock_vars
                    if not raw_sizes_list and not saw_variant_items:
                        raw_sizes = h.get("sizes")
                        if isinstance(raw_sizes, list):
                            for s in raw_sizes:
                                if isinstance(s, dict) and s.get("name"):
                                    raw_sizes_list.append(str(s["name"]).strip())
                                elif isinstance(s, str):
                                    raw_sizes_list.append(s.strip())
                    if not in_stock_hit:
                        continue
                    gender = self.normalizer.extract_gender(full_title, url_str)
                    category = self._detect_category(full_title)
                    sizes = normalize_sizes(raw_sizes_list, gender=gender, category=category)

                    pid = str(h.get("objectID") or h.get("id") or "")

                    offer = Offer(
                        store_id=self.deporvillage.store_id,
                        store_name=self.deporvillage.store_name,
                        product_id=pid,
                        title=full_title,
                        brand=brand,
                        price=price,
                        original_price=orig_price,
                        url=url_str,
                        image_url=img_url,
                        gallery_images=gallery_urls,
                        available_sizes=sizes,
                        in_stock=True
                    )

                    cluster_key = self.normalizer.extract_cluster_key(offer)
                    canonical_base, _ = self.normalizer.clean_title(offer.title)
                    canonical = f"{brand} {canonical_base.title()}" if brand and brand.lower() not in canonical_base.lower() else canonical_base.title()

                    batch.append({
                        "cluster_key": cluster_key,
                        "canonical_name": canonical,
                        "brand": brand,
                        "category": category,
                        "gender": gender,
                        "offer": offer
                    })

                    total_indexed += 1
                    q_indexed += 1
                    added_in_page += 1
                    if len(batch) >= self.BATCH_SIZE:
                        self._flush_batch(batch)

                    if total_indexed >= max_items or q_indexed >= q_cap:
                        break

                if added_in_page == 0:
                    break

                page += 1
                time.sleep(0.1)

        self._flush_batch(batch)
        duration = time.time() - start_time
        self.db.record_crawl_log("deporvillage", "catalog", total_indexed, duration, session_id=self.current_session_id)
        logger.info(f"[Deporvillage] Indexed {total_indexed} products in {round(duration, 1)}s.")
        return total_indexed

    def crawl_alltricks(self, max_items: int = 500) -> int:
        """Crawl Alltricks catalog via Constructor.io API across sports categories."""
        start_time = time.time()
        logger.info(f"[Alltricks] Starting catalog crawl (target: {max_items} items)...")
        total_indexed = 0
        seen_urls = set()
        batch: List[Dict[str, Any]] = []
        queries = [
            "running", "scarpe", "trail running", "trekking", "outdoor", "giacca gore-tex",
            "garmin", "polar", "suunto", "coros", "fascia cardio", "hrm", "cardiofrequenzimetro", "shokz", "wahoo", "orologio gps",
            "salomon speedcross", "hoka", "asics", "zaino idratazione",
            "maglia termica", "ciclismo", "fitness"
        ]

        for q_idx, q in enumerate(queries):
            if total_indexed >= max_items:
                break
            q_cap = self._bucket_cap(total_indexed, max_items, len(queries) - q_idx)
            q_indexed = 0
            page = 1
            while total_indexed < max_items and q_indexed < q_cap:
                quoted = urllib.parse.quote(q)
                url = f"{self.alltricks.api_base}/{quoted}?key={self.alltricks.api_key}&num_results_per_page=30&page={page}"
                data = self.alltricks._fetch_json(url)
                if not data or not isinstance(data, dict):
                    break

                results = data.get("response", {}).get("results", [])
                if not results:
                    break

                added_in_page = 0
                for item in results:
                    title = item.get("value")
                    d = item.get("data") or {}
                    raw_url = (d.get("url") or "").split("?")[0].strip()

                    raw_price = d.get("sale_price") or d.get("price")
                    price = self.alltricks.parse_price(raw_price)

                    if not title or not price or price <= 0 or price >= self.alltricks.MAX_VALID_PRICE or not raw_url or raw_url in seen_urls:
                        continue
                    seen_urls.add(raw_url)

                    brand = d.get("brand")
                    if not brand or not isinstance(brand, str):
                        brand = None
                    brand = self.normalizer.extract_brand(title, brand)

                    full_title = f"{brand} {title}" if brand and not title.lower().startswith(brand.lower()) else title
                    list_price = self.alltricks.parse_price(d.get("price"))
                    orig_price = list_price if (list_price and list_price < self.alltricks.MAX_VALID_PRICE and list_price > price) else None

                    img_url = d.get("image_url")
                    pid = self.alltricks.extract_canonical_product_id(raw_url, fallback_id=d.get("id") or item.get("variation_id")) or ""
                    if self.fast_mode:
                        pdp = {}
                    else:
                        time.sleep(0.12)
                        pdp = self.alltricks.fetch_pdp_details(raw_url, title=full_title)
                    gallery = self.alltricks._merge_gallery_dedupe_thumbs(img_url, pdp.get("gallery_images") or [])

                    offer = Offer(
                        store_id=self.alltricks.store_id,
                        store_name=self.alltricks.store_name,
                        product_id=pid,
                        title=full_title,
                        brand=brand,
                        price=price,
                        original_price=orig_price,
                        url=raw_url,
                        image_url=img_url or (gallery[0] if gallery else None),
                        gallery_images=gallery[:8],
                        available_sizes=pdp.get("sizes") or [],
                        in_stock=True if pdp.get("in_stock") is None else bool(pdp["in_stock"]),
                    )

                    cluster_key = self.normalizer.extract_cluster_key(offer)
                    canonical_base, _ = self.normalizer.clean_title(offer.title)
                    gender = self.normalizer.extract_gender(offer.title, offer.url)
                    canonical = f"{brand} {canonical_base.title()}" if brand and brand.lower() not in canonical_base.lower() else canonical_base.title()
                    category = self._detect_category(offer.title)

                    batch.append({
                        "cluster_key": cluster_key,
                        "canonical_name": canonical,
                        "brand": brand,
                        "category": category,
                        "gender": gender,
                        "offer": offer
                    })

                    total_indexed += 1
                    q_indexed += 1
                    added_in_page += 1
                    if len(batch) >= self.BATCH_SIZE:
                        self._flush_batch(batch)

                    if total_indexed >= max_items or q_indexed >= q_cap:
                        break

                if added_in_page == 0:
                    break

                page += 1
                time.sleep(0.1)

        self._flush_batch(batch)
        duration = time.time() - start_time
        self.db.record_crawl_log("alltricks", "catalog", total_indexed, duration, session_id=self.current_session_id)
        logger.info(f"[Alltricks] Indexed {total_indexed} products in {round(duration, 1)}s.")
        return total_indexed

    def crawl_decathlon(self, max_items: int = 500, cat_urls_override: Optional[List[str]] = None) -> int:
        """Crawl Decathlon Italy catalog across top sports, running gear, padel & cycling."""
        start_time = time.time()
        logger.info(f"[Decathlon] Starting catalog crawl (target: {max_items} items)...")
        total_indexed = 0
        seen_urls = set()
        batch: List[Dict[str, Any]] = []

        # Category pages + search terms for maximum catalog coverage
        cat_urls = cat_urls_override or [
            "https://www.decathlon.it/tutti-gli-sport/running/scarpe-running",
            "https://www.decathlon.it/tutti-gli-sport/running/abbigliamento-running",
            "https://www.decathlon.it/tutti-gli-sport/trail-running",
            "https://www.decathlon.it/tutti-gli-sport/ciclismo/accessori-bici",
            "https://www.decathlon.it/tutti-gli-sport/fitness-palestra",
            "https://www.decathlon.it/tutti-gli-sport/padel",
            "https://www.decathlon.it/tutti-gli-sport/tennis",
            "https://www.decathlon.it/tutti-gli-sport/basket",
            "https://www.decathlon.it/tutti-gli-sport/sport-invernali",
            "https://www.decathlon.it/tutti-gli-sport/snowboard",
            "https://www.decathlon.it/tutti-gli-sport/calcio/scarpe-calcio",
            "https://www.decathlon.it/search?Ntt=scarpe+calcetto",
            "https://www.decathlon.it/tutti-gli-sport/nuoto",
            "https://www.decathlon.it/search?Ntt=occhialini+nuoto",
            "https://www.decathlon.it/search?Ntt=gel+energetici+running",
            "https://www.decathlon.it/search?Ntt=orologio+gps+running",
            "https://www.decathlon.it/search?Ntt=fascia+cardio",
            "https://www.decathlon.it/search?Ntt=coros",
            "https://www.decathlon.it/search?Ntt=suunto",
            "https://www.decathlon.it/search?Ntt=polar+orologio",
            "https://www.decathlon.it/search?Ntt=shokz",
        ]

        for cat_idx, cat_url in enumerate(cat_urls):
            if total_indexed >= max_items:
                break
            cat_cap = self._bucket_cap(total_indexed, max_items, len(cat_urls) - cat_idx)
            cat_indexed = 0
            html = self.decathlon._fetch_html(cat_url)
            if not html:
                continue

            soup = BeautifulSoup(html, "html.parser")
            raw_url_to_sizes = self.decathlon.extract_rsc_raw_sizes(soup)

            articles = soup.find_all("article")
            for art in articles:
                try:
                    title = None
                    h2 = art.find("h2")
                    if h2:
                        title = h2.get_text(strip=True)
                    if not title:
                        a_label = art.find("a", attrs={"aria-label": True})
                        if a_label and a_label.get("aria-label"):
                            title = a_label["aria-label"].strip()
                    if not title:
                        continue

                    link_el = art.find("a", href=lambda h: h and "/p/" in h)
                    if not link_el or not link_el.get("href"):
                        continue
                    raw_href = link_el["href"]
                    product_url = urllib.parse.urljoin(self.decathlon.base_url, raw_href)
                    if product_url in seen_urls:
                        continue
                    seen_urls.add(product_url)
                    clean_rel = raw_href.split("?")[0]
                    raw_sizes = raw_url_to_sizes.get(clean_rel) or raw_url_to_sizes.get(raw_href) or []
                    gender = self.normalizer.extract_gender(title, product_url)
                    category = self._detect_category(title)
                    sizes = normalize_sizes(raw_sizes, gender=gender, category=category)

                    # Prices
                    price_blocks = art.select(".vp-price-amount, [class*='price-amount']")
                    price = None
                    orig_price = None

                    for pb in price_blocks:
                        t = pb.get_text(strip=True)
                        val = self.decathlon.parse_price(t)
                        if val:
                            if "precedente" in t.lower() or "prima" in t.lower():
                                orig_price = val
                            else:
                                price = val

                    if not price:
                        text_match = re.search(r"Prezzo attuale\s*([\d\.,]+)", art.get_text())
                        if text_match:
                            price = self.decathlon.parse_price(text_match.group(1))

                    if not price:
                        continue

                    brand = self.normalizer.extract_brand(title)
                    img_el = art.find("img")
                    img_url = (img_el.get("src") or img_el.get("data-src")) if img_el else None

                    if orig_price and orig_price <= price:
                        orig_price = None
                    pid = self.decathlon.extract_canonical_product_id(product_url)

                    offer = Offer(
                        store_id=self.decathlon.store_id,
                        store_name=self.decathlon.store_name,
                        product_id=pid,
                        title=title,
                        brand=brand,
                        price=price,
                        original_price=orig_price,
                        url=product_url,
                        image_url=img_url,
                        available_sizes=sizes,
                        in_stock=True
                    )

                    cluster_key = self.normalizer.extract_cluster_key(offer)
                    canonical_base, _ = self.normalizer.clean_title(offer.title)
                    gender = self.normalizer.extract_gender(offer.title, offer.url)
                    canonical = f"{brand} {canonical_base.title()}" if brand and brand.lower() not in canonical_base.lower() else canonical_base.title()
                    category = self._detect_category(offer.title)

                    batch.append({
                        "cluster_key": cluster_key,
                        "canonical_name": canonical,
                        "brand": brand,
                        "category": category,
                        "gender": gender,
                        "offer": offer
                    })

                    total_indexed += 1
                    cat_indexed += 1
                    if len(batch) >= self.BATCH_SIZE:
                        self._flush_batch(batch)

                    if total_indexed >= max_items or cat_indexed >= cat_cap:
                        break
                except Exception:
                    continue

        # If more items needed, query search pagination
        queries = ["running", "garmin", "polar", "suunto", "coros", "fascia cardio", "shokz", "wahoo", "asics", "nike pegasus", "salomon trail", "bici corsa", "padel racchetta"]
        for q in queries:
            if total_indexed >= max_items:
                break
            for from_offset in (0, 40, 80):
                if total_indexed >= max_items:
                    break
                url = f"{self.decathlon.base_url}/it/search?Ntt={urllib.parse.quote(q)}&from={from_offset}&size=40"
                html = self.decathlon._fetch_html(url)
                if not html:
                    break

                soup = BeautifulSoup(html, "html.parser")
                raw_url_to_sizes = self.decathlon.extract_rsc_raw_sizes(soup)
                articles = soup.find_all("article")
                if not articles:
                    break

                for art in articles:
                    try:
                        title = None
                        h2 = art.find("h2")
                        if h2:
                            title = h2.get_text(strip=True)
                        if not title:
                            a_label = art.find("a", attrs={"aria-label": True})
                            if a_label and a_label.get("aria-label"):
                                title = a_label["aria-label"].strip()
                        if not title:
                            continue

                        link_el = art.find("a", href=lambda h: h and "/p/" in h)
                        if not link_el or not link_el.get("href"):
                            continue
                        raw_href = link_el["href"]
                        product_url = urllib.parse.urljoin(self.decathlon.base_url, raw_href)
                        if product_url in seen_urls:
                            continue
                        seen_urls.add(product_url)
                        clean_rel = raw_href.split("?")[0]
                        raw_sizes = raw_url_to_sizes.get(clean_rel) or raw_url_to_sizes.get(raw_href) or []
                        gender = self.normalizer.extract_gender(title, product_url)
                        category = self._detect_category(title)
                        sizes = normalize_sizes(raw_sizes, gender=gender, category=category)

                        price_blocks = art.select(".vp-price-amount, [class*='price-amount']")
                        price = None
                        orig_price = None
                        for pb in price_blocks:
                            t = pb.get_text(strip=True)
                            val = self.decathlon.parse_price(t)
                            if val:
                                if "precedente" in t.lower() or "prima" in t.lower():
                                    orig_price = val
                                else:
                                    price = val
                        if not price:
                            import re
                            text_match = re.search(r"Prezzo attuale\s*([\d\.,]+)", art.get_text())
                            if text_match:
                                price = self.decathlon.parse_price(text_match.group(1))

                        if not price:
                            continue

                        brand = self.normalizer.extract_brand(title)
                        img_el = art.find("img")
                        img_url = (img_el.get("src") or img_el.get("data-src")) if img_el else None

                        if orig_price and orig_price <= price:
                            orig_price = None
                        pid = self.decathlon.extract_canonical_product_id(product_url)

                        offer = Offer(
                            store_id=self.decathlon.store_id,
                            store_name=self.decathlon.store_name,
                            product_id=pid,
                            title=title,
                            brand=brand,
                            price=price,
                            original_price=orig_price,
                            url=product_url,
                            image_url=img_url,
                            available_sizes=sizes,
                            in_stock=True
                        )

                        cluster_key = self.normalizer.extract_cluster_key(offer)
                        canonical_base, _ = self.normalizer.clean_title(offer.title)
                        gender = self.normalizer.extract_gender(offer.title, offer.url)
                        canonical = f"{brand} {canonical_base.title()}" if brand and brand.lower() not in canonical_base.lower() else canonical_base.title()
                        category = self._detect_category(offer.title, url=offer.url)

                        batch.append({
                            "cluster_key": cluster_key,
                            "canonical_name": canonical,
                            "brand": brand,
                            "category": category,
                            "gender": gender,
                            "offer": offer
                        })

                        total_indexed += 1
                        if len(batch) >= self.BATCH_SIZE:
                            self._flush_batch(batch)

                        if total_indexed >= max_items:
                            break
                    except Exception:
                        continue
                time.sleep(0.2)

        self._flush_batch(batch)
        duration = time.time() - start_time
        self.db.record_crawl_log("decathlon", "catalog", total_indexed, duration, session_id=self.current_session_id)
        logger.info(f"[Decathlon] Indexed {total_indexed} products in {round(duration, 1)}s.")
        return total_indexed

    def crawl_nike(self, max_items: int = 500) -> int:
        """Crawl official Nike Italy catalog categories and index canonical products."""
        start_time = time.time()
        logger.info(f"[Nike] Starting catalog crawl (target: {max_items} items)...")
        base_cat_urls = [
            ("https://www.nike.com/it/w/saldi-running-37v7jz3yaep", "running_shoes", "Unisex"),
            ("https://www.nike.com/it/w/running-scarpe-37v7jzy7ok", "running_shoes", "Unisex"),
            ("https://www.nike.com/it/w/uomo-running-scarpe-37v7jz180yzy7ok", "running_shoes", "Uomo"),
            ("https://www.nike.com/it/w/donna-running-scarpe-37v7jz5e1x6zy7ok", "running_shoes", "Donna"),
            ("https://www.nike.com/it/w/trail-running-scarpe-37v7jzbp9wizy7ok", "trail_running", "Unisex"),
            ("https://www.nike.com/it/w/running-abbigliamento-37v7jz6ymx6", "apparel", "Unisex"),
            ("https://www.nike.com/it/w/acg-35t49", "outdoor", "Unisex"),
            ("https://www.nike.com/it/w/fitness-training-scarpe-58jtozy7ok", "fitness", "Unisex"),
        ]

        batch: List[Dict[str, Any]] = []
        total_indexed = 0
        seen_urls = set()

        for cat_idx, (cat_url, default_cat, default_gender) in enumerate(base_cat_urls):
            if total_indexed >= max_items:
                break
            cat_cap = self._bucket_cap(total_indexed, max_items, len(base_cat_urls) - cat_idx)
            cat_indexed = 0
            try:
                html = self.nike._fetch_html(cat_url)
                if not html:
                    continue

                offers = self.nike._parse_wall_products(
                    html,
                    limit=min(max_items - total_indexed, cat_cap),
                    fetch_sizes=not self.fast_mode,
                )
                for offer in offers:
                    if offer.url in seen_urls:
                        continue
                    seen_urls.add(offer.url)
                    if not offer.available_sizes and not self.fast_mode:
                        offer.available_sizes = self.nike.fetch_sizes(offer.url)

                    cluster_key = self.normalizer.extract_cluster_key(offer)
                    canonical_base, _ = self.normalizer.clean_title(offer.title)
                    gender = self.normalizer.extract_gender(offer.title, offer.url) or default_gender
                    canonical = f"Nike {canonical_base.title()}" if "nike" not in canonical_base.lower() else canonical_base.title()
                    category = self._detect_category(offer.title) or default_cat

                    batch.append({
                        "cluster_key": cluster_key,
                        "canonical_name": canonical,
                        "brand": "Nike",
                        "category": category,
                        "gender": gender,
                        "offer": offer
                    })
                    total_indexed += 1
                    cat_indexed += 1

                    if len(batch) >= self.BATCH_SIZE:
                        self._flush_batch(batch)

                    if total_indexed >= max_items or cat_indexed >= cat_cap:
                        break
            except Exception as e:
                logger.error(f"[Nike] Error crawling category {cat_url}: {e}")

        self._flush_batch(batch)
        duration = time.time() - start_time
        self.db.record_crawl_log("nike", "catalog", total_indexed, duration, session_id=self.current_session_id)
        logger.info(f"[Nike] Indexed {total_indexed} products in {round(duration, 1)}s.")
        return total_indexed

    def crawl_adidas(self, max_items: int = 500) -> int:
        """Crawl Adidas Italy official catalog across running, trail, terrex, and apparel."""
        start_time = time.time()
        logger.info(f"[Adidas] Starting catalog crawl (target: {max_items} items)...")
        total_indexed = 0
        seen_urls = set()
        batch: List[Dict[str, Any]] = []

        categories = [
            ("running", "running_shoes", "Unisex"),
            ("trail-running", "trail_running", "Unisex"),
            ("terrex", "outdoor", "Unisex"),
            ("giacche-outdoor", "apparel", "Unisex"),
            ("scarpe-uomo-running", "running_shoes", "Uomo"),
            ("scarpe-donna-running", "running_shoes", "Donna"),
            ("abbigliamento-running", "apparel", "Unisex"),
        ]

        for cat_idx, (query_tag, fallback_cat, default_gender) in enumerate(categories):
            if total_indexed >= max_items:
                break
            cat_cap = self._bucket_cap(total_indexed, max_items, len(categories) - cat_idx)
            cat_indexed = 0
            start_idx = 0
            while total_indexed < max_items and cat_indexed < cat_cap:
                params = {
                    "sitePath": "it",
                    "query": query_tag,
                    "start": start_idx
                }
                try:
                    data = self.adidas._fetch_json(self.adidas.taxonomy_api_url, params=params)
                except Exception as e:
                    logger.debug(f"[Adidas] Error querying {query_tag}: {e}")
                    break

                if not data or not isinstance(data, dict):
                    break

                items = data.get("itemList", {}).get("items", [])
                if not items:
                    break

                for p in items:
                    try:
                        name = p.get("displayName")
                        if not name:
                            continue

                        raw_price = p.get("salePrice") or p.get("price")
                        price = float(raw_price) if raw_price is not None else None
                        if not price or price <= 0:
                            continue

                        list_price = p.get("price")
                        orig_price = float(list_price) if list_price and float(list_price) > price else None

                        link = p.get("link")
                        if not link:
                            continue
                        url = urllib.parse.urljoin(self.adidas.base_url, link)
                        if url in seen_urls:
                            continue
                        seen_urls.add(url)

                        gallery = self.adidas.extract_gallery_from_item(p, limit=8)
                        img_url = gallery[0] if gallery else None

                        pid = str(p.get("productId") or p.get("modelId") or "")
                        raw_sizes = p.get("availableSizes", [])
                        gender = self.normalizer.extract_gender(name, url) or default_gender
                        category = self._detect_category(name)
                        if category == "running_shoes" and fallback_cat != "running_shoes":
                            category = fallback_cat
                        sizes = normalize_sizes(raw_sizes, gender=gender, category=category)
                        in_stock = p.get("orderable", True)

                        offer = Offer(
                            store_id=self.adidas.store_id,
                            store_name=self.adidas.store_name,
                            product_id=pid,
                            title=name,
                            brand="Adidas",
                            price=price,
                            original_price=orig_price,
                            url=url,
                            image_url=img_url,
                            gallery_images=gallery,
                            available_sizes=sizes,
                            in_stock=in_stock
                        )

                        cluster_key = self.normalizer.extract_cluster_key(offer)
                        canonical_base, _ = self.normalizer.clean_title(offer.title)
                        canonical = f"Adidas {canonical_base.title()}" if not canonical_base.lower().startswith("adidas") else canonical_base.title()

                        batch.append({
                            "cluster_key": cluster_key,
                            "canonical_name": canonical,
                            "brand": "Adidas",
                            "category": category,
                            "gender": gender,
                            "offer": offer
                        })

                        total_indexed += 1
                        cat_indexed += 1
                        if len(batch) >= self.BATCH_SIZE:
                            self._flush_batch(batch)

                        if total_indexed >= max_items or cat_indexed >= cat_cap:
                            break
                    except Exception as e:
                        logger.debug(f"[Adidas] Offer parse error: {e}")
                        continue

                start_idx += len(items)
                total_count = data.get("itemList", {}).get("count")
                if total_count is not None and start_idx >= int(total_count):
                    break
                time.sleep(0.15)

        self._flush_batch(batch)
        duration = time.time() - start_time
        self.db.record_crawl_log("adidas", "catalog", total_indexed, duration, session_id=self.current_session_id)
        logger.info(f"[Adidas] Indexed {total_indexed} products in {round(duration, 1)}s.")
        return total_indexed

    def crawl_puma(self, max_items: int = 500) -> int:
        """Crawl Puma Italy official catalog across running, HYROX, trail, training, football, and basketball."""
        from concurrent.futures import ThreadPoolExecutor

        start_time = time.time()
        logger.info(f"[Puma] Starting catalog crawl (target: {max_items} items)...")
        total_indexed = 0
        batch: List[Dict[str, Any]] = []
        seen_variants = set()
        master_cache: Dict[str, Optional[Dict[str, Any]]] = {}

        categories = [
            (
                "//catalog01/it_IT/categories<{catalog01_sports}/categories<{catalog01_sports_collections0performance0running}/categories<{catalog01_sports_collections0performance0running_collections0performance0running0shoes}/",
                "running_shoes",
                "Unisex",
            ),
            (
                "//catalog01/it_IT/categories<{catalog01_sports}/categories<{catalog01_sports_collections0performance0running}/categories<{catalog01_sports_collections0performance0running_collections0running0trail}/",
                "trail_running",
                "Unisex",
            ),
            (
                "//catalog01/it_IT/categories<{catalog01_sports}/categories<{catalog01_sports_sports0fitness0and0training}/categories<{catalog01_sports_sports0fitness0and0training_sports0fitness0and0training0hyrox}/",
                "fitness",
                "Unisex",
            ),
            (
                "//catalog01/it_IT/categories<{catalog01_sports}/categories<{catalog01_sports_collections0performance0running}/categories<{catalog01_sports_collections0performance0running_collections0performance0running0apparel}/",
                "apparel",
                "Unisex",
            ),
            (
                "//catalog01/it_IT/categories<{catalog01_sports}/categories<{catalog01_sports_collections0performance0running}/categories<{catalog01_sports_collections0performance0running_collections0performance0running0accessories}/",
                "gear",
                "Unisex",
            ),
            (
                "//catalog01/it_IT/categories<{catalog01_sports}/categories<{catalog01_sports_sports0fitness0and0training}/categories<{catalog01_sports_sports0fitness0and0training_sports0fitness0and0training0gym0shoes}/",
                "fitness",
                "Unisex",
            ),
            (
                "//catalog01/it_IT/categories<{catalog01_sports}/categories<{catalog01_sports_sports0fitness0and0training}/categories<{catalog01_sports_sports0fitness0and0training_sports0fitness0and0training0gym0styles}/",
                "apparel",
                "Unisex",
            ),
            (
                "//catalog01/it_IT/categories<{catalog01_sports}/categories<{catalog01_sports_collections0performance0football}/categories<{catalog01_sports_collections0performance0football_collections0performance0football0boots}/",
                "football_boots",
                "Unisex",
            ),
            (
                "//catalog01/it_IT/categories<{catalog01_sports}/categories<{catalog01_sports_collections0performance0basketball}/categories<{catalog01_sports_collections0performance0basketball_collections0basketball0shoes}/",
                "basketball",
                "Unisex",
            ),
            (
                "//catalog01/it_IT/categories<{catalog01_sports}/categories<{catalog01_sports_collections0performance0football}/categories<{catalog01_sports_collections0performance0football_collections0football0apparel}/",
                "apparel",
                "Unisex",
            ),
            (
                "//catalog01/it_IT/categories<{catalog01_sports}/categories<{catalog01_sports_collections0performance0basketball}/categories<{catalog01_sports_collections0performance0basketball_collections0basketball0apparel}/",
                "apparel",
                "Unisex",
            ),
        ]

        page_size = 48

        for cat_idx, (location, fallback_cat, default_gender) in enumerate(categories):
            if total_indexed >= max_items:
                break
            per_cat_cap = self._bucket_cap(total_indexed, max_items, len(categories) - cat_idx)
            start_idx = 0
            cat_indexed = 0

            while total_indexed < max_items and cat_indexed < per_cat_cap:
                sec = self.puma.search_catalog_graphql(
                    location=location,
                    limit=page_size,
                    start_index=start_idx,
                    view="lister",
                )
                items = sec.get("items") or []
                if not items:
                    break

                page_candidates: List[Dict[str, Any]] = []
                for item in items:
                    try:
                        hit = item.get("productSearchHit") or {}
                        vp = hit.get("variantProduct") or {}
                        mp = hit.get("masterProduct") or {}

                        master_id = str(vp.get("masterId") or hit.get("masterId") or mp.get("id") or "").strip()
                        color_val = str(vp.get("colorValue") or hit.get("color") or "").strip()
                        variant_id = str(vp.get("id") or item.get("id") or f"{master_id}_{color_val}").strip()
                        if not master_id or not variant_id or variant_id in seen_variants:
                            continue

                        name = (vp.get("header") or vp.get("name") or mp.get("header") or mp.get("name") or "").strip()
                        if not name:
                            continue

                        if vp.get("orderable") is False:
                            continue

                        price, orig_price = self.puma.extract_prices(vp.get("productPrice"))
                        if not price or price <= 0:
                            continue

                        seen_variants.add(variant_id)
                        gallery = self.puma.extract_gallery_from_images(vp.get("images"), preview=vp.get("preview"), limit=8)
                        page_candidates.append({
                            "master_id": master_id,
                            "color_value": color_val,
                            "variant_id": variant_id,
                            "name": name,
                            "price": price,
                            "orig_price": orig_price,
                            "gallery": gallery,
                        })
                    except Exception as e:
                        logger.debug(f"[Puma] Candidate parse error: {e}")
                        continue

                missing_masters = [
                    mid for mid in dict.fromkeys(c["master_id"] for c in page_candidates)
                    if mid not in master_cache
                ]
                if missing_masters:
                    with ThreadPoolExecutor(max_workers=min(len(missing_masters), 6)) as pool:
                        fetched = list(pool.map(self.puma.fetch_product_details_by_master, missing_masters))
                    for mid, pdata in zip(missing_masters, fetched):
                        master_cache[mid] = pdata

                for c in page_candidates:
                    try:
                        prod = master_cache.get(c["master_id"])
                        var = self.puma._match_variation(prod, c["color_value"]) if prod else None
                        slug = (var.get("slug") if isinstance(var, dict) else None) or (prod.get("slug") if prod else None)
                        url = self.puma.build_pdp_url(
                            master_id=c["master_id"],
                            color_value=c["color_value"],
                            slug=slug,
                            title=c["name"],
                        )

                        category = self._detect_category(c["name"], url=url)
                        if category == "non_sport":
                            continue
                        if category in ("shoes", "gear") and fallback_cat not in ("shoes", "gear"):
                            category = fallback_cat

                        var_gender = var.get("gender") if isinstance(var, dict) else None
                        resolved_puma_gender = self.puma._resolve_puma_gender(var_gender, title=c["name"], url=url)
                        if resolved_puma_gender == "women":
                            gender = "Donna"
                        elif resolved_puma_gender == "men":
                            gender = "Uomo"
                        else:
                            gender = self.normalizer.extract_gender(c["name"], url) or default_gender

                        sizes: List[str] = []
                        gallery = c["gallery"]
                        in_stock = False
                        if isinstance(var, dict):
                            sizes = self.puma.extract_verified_sizes_from_variation(var, title=c["name"], url=url)
                            var_gallery = self.puma.extract_gallery_from_images(
                                var.get("images"),
                                preview=var.get("preview"),
                                limit=8,
                            )
                            if var_gallery:
                                gallery = var_gallery
                            in_stock = bool(var.get("orderable")) and bool(sizes)

                        if not in_stock:
                            continue

                        offer = Offer(
                            store_id=self.puma.store_id,
                            store_name=self.puma.store_name,
                            product_id=c["variant_id"],
                            title=c["name"],
                            brand="Puma",
                            price=c["price"],
                            original_price=c["orig_price"],
                            url=url,
                            image_url=gallery[0] if gallery else None,
                            gallery_images=gallery,
                            available_sizes=sizes,
                            in_stock=in_stock,
                        )

                        cluster_key = self.normalizer.extract_cluster_key(offer)
                        canonical = self.normalizer.build_canonical_display_name(offer.title, "Puma")

                        batch.append({
                            "cluster_key": cluster_key,
                            "canonical_name": canonical,
                            "brand": "Puma",
                            "category": category,
                            "gender": gender,
                            "offer": offer,
                        })

                        total_indexed += 1
                        cat_indexed += 1
                        if len(batch) >= self.BATCH_SIZE:
                            self._flush_batch(batch)

                        if total_indexed >= max_items or cat_indexed >= per_cat_cap:
                            break
                    except Exception as e:
                        logger.debug(f"[Puma] Offer parse error: {e}")
                        continue

                start_idx += len(items)
                total_items = (sec.get("results") or {}).get("totalItems")
                if total_items is not None and start_idx >= int(total_items):
                    break
                time.sleep(0.1)

        self._flush_batch(batch)
        duration = time.time() - start_time
        self.db.record_crawl_log("puma", "catalog", total_indexed, duration, session_id=self.current_session_id)
        logger.info(f"[Puma] Indexed {total_indexed} products in {round(duration, 1)}s.")
        return total_indexed

    def crawl_tradeinn(self, max_items: int = 500) -> int:
        """Crawl Tradeinn catalog across sports categories."""
        start_time = time.time()
        logger.info(f"[Tradeinn] Starting catalog crawl (target: {max_items} items)...")
        queries = [
            "running", "scarpe running", "trail running", "garmin", "smartwatch",
            "polar", "suunto", "coros", "fascia cardio", "hrm", "cardiofrequenzimetro", "wahoo", "shokz", "ciclocomputer",
            "bullpadel", "racchetta padel", "racchetta tennis", "babolat pure drive",
            "scarpe calcio", "mercurial", "scarponi sci", "atomic", "occhialini nuoto",
            "ciclismo", "rullo", "oakley", "enervit"
        ]
        total_indexed = 0
        seen_urls = set()
        batch: List[Dict[str, Any]] = []

        for q_idx, q in enumerate(queries):
            if total_indexed >= max_items:
                break
            q_cap = self._bucket_cap(total_indexed, max_items, len(queries) - q_idx)
            try:
                offers = self.tradeinn.search(q, limit=min(max_items - total_indexed, q_cap, 60))
                for offer in offers:
                    if not offer.url or offer.url in seen_urls:
                        continue
                    seen_urls.add(offer.url)
                    brand = self.normalizer.extract_brand(offer.title, offer.brand, url=offer.url)
                    cleaned_title, _ = self.normalizer.clean_title(offer.title, brand)
                    category = self._detect_category(offer.title, url=offer.url)
                    gender = self.normalizer.extract_gender(offer.title, offer.url)
                    cluster_key = self.normalizer.extract_cluster_key(offer)
                    canonical = f"{brand} {cleaned_title}".strip() if brand else cleaned_title

                    batch.append({
                        "cluster_key": cluster_key,
                        "canonical_name": canonical,
                        "brand": brand,
                        "category": category,
                        "gender": gender,
                        "offer": offer
                    })
                    total_indexed += 1
                    if len(batch) >= self.BATCH_SIZE:
                        self._flush_batch(batch)

                    if total_indexed >= max_items:
                        break
            except Exception as e:
                logger.debug(f"[Tradeinn] Crawl query {q} error: {e}")

        self._flush_batch(batch)
        duration = time.time() - start_time
        self.db.record_crawl_log("tradeinn", "catalog", total_indexed, duration, session_id=self.current_session_id)
        logger.info(f"[Tradeinn] Indexed {total_indexed} products in {round(duration, 1)}s.")
        return total_indexed

    def crawl_df_sport(self, max_items: int = 500) -> int:
        """Crawl DF Sport Specialist catalog via Shopify collections + targeted search queries."""
        return self._crawl_shopify_store(self.df_sport, max_items=max_items)

    def crawl_sportler(self, max_items: int = 500) -> int:
        """Crawl Sportler catalog across verified /it/l/ category listings with FactFinder fallback."""
        start_time = time.time()
        logger.info(f"[Sportler] Starting catalog crawl (target: {max_items} items)...")
        cat_urls = [
            "https://www.sportler.com/it/l/scarpe_running-uomo",
            "https://www.sportler.com/it/l/scarpe_running-donna",
            "https://www.sportler.com/it/l/scarpe_trail_running-uomo",
            "https://www.sportler.com/it/l/maglie_running_trail",
            "https://www.sportler.com/it/l/scarpe_da_montagna-uomo",
            "https://www.sportler.com/it/l/scarpe_da_trekking-donna",
            "https://www.sportler.com/it/l/elettronica",
            "https://www.sportler.com/it/l/ciclocomputer",
            "https://www.sportler.com/it/l/occhiali",
            "https://www.sportler.com/it/l/scarpe_training-uomo",
            "https://www.sportler.com/it/l/scarpe-fitness_training-donna",
            "https://www.sportler.com/it/l/scarpe-calcio",
            "https://www.sportler.com/it/l/scarpe_basket",
            "https://www.sportler.com/it/l/scarpe_ciclismo-uomo",
            "https://www.sportler.com/it/l/rulli_bicicletta",
            "https://www.sportler.com/it/l/scarponi_da_sci-uomo",
            "https://www.sportler.com/it/l/scarponi_da_sci-donna",
        ]
        total_indexed = 0
        seen_urls = set()
        batch: List[Dict[str, Any]] = []

        def _append_offer(offer: Offer) -> bool:
            nonlocal total_indexed
            if not offer.url or offer.url in seen_urls:
                return False
            seen_urls.add(offer.url)
            brand = self.normalizer.extract_brand(offer.title, offer.brand, url=offer.url)
            offer.brand = brand
            cleaned_title, _ = self.normalizer.clean_title(offer.title, brand)
            category = self._detect_category(offer.title, url=offer.url)
            if category == "non_sport":
                return False
            gender = self.normalizer.extract_gender(offer.title, offer.url)
            cluster_key = self.normalizer.extract_cluster_key(offer)
            canonical = f"{brand} {cleaned_title}".strip() if brand else cleaned_title

            batch.append({
                "cluster_key": cluster_key,
                "canonical_name": canonical,
                "brand": brand,
                "category": category,
                "gender": gender,
                "offer": offer,
            })
            total_indexed += 1
            if len(batch) >= self.BATCH_SIZE:
                self._flush_batch(batch)
            return True

        # 1. Primary path: structured /it/l/ category listings (96 products/page, zero PDP fetches)
        for cat_idx, base_cat_url in enumerate(cat_urls):
            if total_indexed >= max_items:
                break
            cat_cap = self._bucket_cap(total_indexed, max_items, len(cat_urls) - cat_idx)
            cat_indexed = 0
            page = 1
            while total_indexed < max_items and cat_indexed < cat_cap and page <= 6:
                url = f"{base_cat_url}?page={page}" if page > 1 else base_cat_url
                html = self.sportler._fetch_html(url)
                if not html:
                    break
                offers = self.sportler.parse_listing_boxes(html, limit=cat_cap - cat_indexed + 10)
                if not offers:
                    break
                added_in_page = 0
                for offer in offers:
                    if _append_offer(offer):
                        cat_indexed += 1
                        added_in_page += 1
                    if total_indexed >= max_items or cat_indexed >= cat_cap:
                        break
                if added_in_page == 0:
                    break
                page += 1
                time.sleep(0.2)

        # 2. Fallback to FactFinder suggest search if category listings yielded 0 items
        if total_indexed == 0:
            queries = [
                "running", "trail running", "scarpe running", "scarpa trekking",
                "garmin", "hoka", "asics", "salomon", "la sportiva", "ciclismo"
            ]
            for q_idx, q in enumerate(queries):
                if total_indexed >= max_items:
                    break
                q_cap = self._bucket_cap(total_indexed, max_items, len(queries) - q_idx)
                try:
                    offers = self.sportler.search(q, limit=min(max_items - total_indexed, q_cap, 40))
                    for offer in offers:
                        _append_offer(offer)
                        if total_indexed >= max_items:
                            break
                except Exception as e:
                    logger.debug(f"[Sportler] Crawl query {q} error: {e}")

        self._flush_batch(batch)
        duration = time.time() - start_time
        self.db.record_crawl_log("sportler", "catalog", total_indexed, duration, session_id=self.current_session_id)
        logger.info(f"[Sportler] Indexed {total_indexed} products in {round(duration, 1)}s.")
        return total_indexed

    def _crawl_shopify_store(self, scraper, max_items: int = 500) -> int:
        """Shared crawler for Shopify stores using verified collection feeds + search queries."""
        start_time = time.time()
        cfg = self.SHOPIFY_CRAWL_CONFIG.get(scraper.store_id, {})
        collections = cfg.get("collections", [])
        queries = cfg.get("queries", [])
        logger.info(f"[{scraper.store_name}] Starting catalog crawl (target: {max_items} items)...")

        total_indexed = 0
        seen_urls = set()
        batch: List[Dict[str, Any]] = []

        def _index_offers(offers: List[Offer]) -> None:
            nonlocal total_indexed
            for offer in offers:
                if total_indexed >= max_items:
                    break
                if not offer.url or offer.url in seen_urls:
                    continue
                seen_urls.add(offer.url)
                brand = self.normalizer.extract_brand(offer.title, offer.brand, url=offer.url)
                cleaned_title, _ = self.normalizer.clean_title(offer.title, brand)
                category = self._detect_category(offer.title, url=offer.url, available_sizes=offer.available_sizes)
                if category == "non_sport":
                    continue
                gender = self.normalizer.extract_gender(offer.title, offer.url)
                cluster_key = self.normalizer.extract_cluster_key(offer)
                canonical = f"{brand} {cleaned_title}".strip() if brand else cleaned_title
                batch.append({
                    "cluster_key": cluster_key,
                    "canonical_name": canonical,
                    "brand": brand,
                    "category": category,
                    "gender": gender,
                    "offer": offer,
                })
                total_indexed += 1
                if len(batch) >= self.BATCH_SIZE:
                    self._flush_batch(batch)

        for col_idx, col in enumerate(collections):
            if total_indexed >= max_items:
                break
            col_cap = min(250, self._bucket_cap(total_indexed, max_items, len(collections) - col_idx))
            try:
                offers = scraper.fetch_collection_offers(col, limit=col_cap)
                _index_offers(offers)
            except Exception as e:
                logger.debug(f"[{scraper.store_name}] Collection '{col}' crawl error: {e}")

        for q_idx, q in enumerate(queries):
            if total_indexed >= max_items:
                break
            q_cap = min(40, self._bucket_cap(total_indexed, max_items, len(queries) - q_idx))
            try:
                offers = scraper.search(q, limit=min(max_items - total_indexed, q_cap))
                _index_offers(offers)
            except Exception as e:
                logger.debug(f"[{scraper.store_name}] Query '{q}' crawl error: {e}")

        self._flush_batch(batch)
        duration = time.time() - start_time
        self.db.record_crawl_log(scraper.store_id, "catalog", total_indexed, duration, session_id=self.current_session_id)
        logger.info(f"[{scraper.store_name}] Indexed {total_indexed} products in {round(duration, 1)}s.")
        return total_indexed

    def crawl_sportit(self, max_items: int = 500) -> int:
        return self._crawl_shopify_store(self.sportit, max_items=max_items)

    def crawl_tennis_point(self, max_items: int = 500) -> int:
        return self._crawl_shopify_store(self.tennis_point, max_items=max_items)

    def crawl_basketballstore(self, max_items: int = 500) -> int:
        return self._crawl_shopify_store(self.basketballstore, max_items=max_items)

    def crawl_nonsolosport(self, max_items: int = 500) -> int:
        return self._crawl_shopify_store(self.nonsolosport, max_items=max_items)

    def crawl_intersport(self, max_items: int = 500) -> int:
        return self._crawl_shopify_store(self.intersport, max_items=max_items)

    def crawl_bshopzone(self, max_items: int = 500) -> int:
        return self._crawl_shopify_store(self.bshopzone, max_items=max_items)

    def crawl_all4cycling(self, max_items: int = 500) -> int:
        return self._crawl_shopify_store(self.all4cycling, max_items=max_items)

    def crawl_evolutionbikes(self, max_items: int = 500) -> int:
        return self._crawl_shopify_store(self.evolutionbikes, max_items=max_items)

    def crawl_athletic(self, max_items: int = 500) -> int:
        return self._crawl_shopify_store(self.athletic, max_items=max_items)

    def crawl_animasportiva(self, max_items: int = 500) -> int:
        return self._crawl_shopify_store(self.animasportiva, max_items=max_items)

    def crawl_pennenteoutdoor(self, max_items: int = 500) -> int:
        return self._crawl_shopify_store(self.pennenteoutdoor, max_items=max_items)

    def crawl_space23(self, max_items: int = 500) -> int:
        return self._crawl_shopify_store(self.space23, max_items=max_items)

    def crawl_promstore(self, max_items: int = 500) -> int:
        return self._crawl_shopify_store(self.promstore, max_items=max_items)

    def crawl_padelproshop(self, max_items: int = 500) -> int:
        return self._crawl_shopify_store(self.padelproshop, max_items=max_items)

    def crawl_mistertennis(self, max_items: int = 500) -> int:
        """Crawl Mister Tennis catalog via Clerk API across tennis and padel categories."""
        start_time = time.time()
        logger.info(f"[Mister Tennis] Starting catalog crawl (target: {max_items} items)...")
        import json
        batch_size = 50
        total_indexed = 0
        seen_urls = set()
        batch: List[Dict[str, Any]] = []
        queries = [
            "scarpe tennis", "scarpe padel", "racchetta tennis", "racchetta padel",
            "asics", "babolat", "head", "nike", "adidas", "bullpadel", "nox", "yonex",
            "abbigliamento tennis", "abbigliamento padel", "borsa tennis", "borsa padel",
        ]

        for q_idx, q in enumerate(queries):
            if total_indexed >= max_items:
                break
            q_cap = self._bucket_cap(total_indexed, max_items, len(queries) - q_idx)
            q_indexed = 0
            offset = 0
            while total_indexed < max_items and q_indexed < q_cap:
                params = {
                    "key": self.mistertennis.clerk_key,
                    "query": q,
                    "limit": batch_size,
                    "offset": offset,
                    "attributes": json.dumps(["name", "price", "list_price", "image", "url", "brand", "id", "sizes"]),
                }
                data = self.mistertennis._fetch_json(self.mistertennis.api_url, params=params)
                if not data or not isinstance(data, dict):
                    break

                products = data.get("product_data", [])
                if not products:
                    break

                added_in_page = 0
                for p in products:
                    try:
                        name = p.get("name")
                        price = self.mistertennis.parse_price(p.get("price"))
                        url = p.get("url")
                        if not name or not price or not url or url in seen_urls:
                            continue
                        seen_urls.add(url)

                        orig_price = self.mistertennis.parse_price(p.get("list_price"))
                        if orig_price and orig_price <= price:
                            orig_price = None
                        brand = self.normalizer.extract_brand(name, p.get("brand"), url=url)
                        image = p.get("image")
                        pid = str(p.get("id")) if p.get("id") else None

                        raw_sizes = p.get("sizes", [])
                        gender = self.normalizer.extract_gender(name, url)
                        category = self._detect_category(name, url=url)
                        if category == "non_sport":
                            continue
                        sizes = normalize_sizes(raw_sizes, gender=gender, category=category)
                        gallery = [image] if image else []
                        in_stock = True
                        if not self.fast_mode and not sizes:
                            time.sleep(0.1)
                            pdp = self.mistertennis.fetch_pdp_details(url, title=name)
                            if pdp.get("in_stock") is False:
                                in_stock = False
                            if pdp.get("sizes"):
                                sizes = pdp["sizes"]
                            if pdp.get("gallery_images"):
                                gallery = pdp["gallery_images"]
                                if image and image not in gallery:
                                    gallery.append(image)

                        offer = Offer(
                            store_id=self.mistertennis.store_id,
                            store_name=self.mistertennis.store_name,
                            product_id=pid,
                            title=name,
                            brand=brand,
                            price=price,
                            original_price=orig_price,
                            url=url,
                            image_url=gallery[0] if gallery else image,
                            gallery_images=gallery[:8],
                            available_sizes=sizes,
                            in_stock=in_stock,
                        )
                        cluster_key = self.normalizer.extract_cluster_key(offer)
                        canonical_base, _ = self.normalizer.clean_title(offer.title, brand)
                        canonical = (
                            f"{brand} {canonical_base.title()}"
                            if brand and brand.lower() not in canonical_base.lower()
                            else canonical_base.title()
                        )
                        batch.append({
                            "cluster_key": cluster_key,
                            "canonical_name": canonical,
                            "brand": brand,
                            "category": category,
                            "gender": gender,
                            "offer": offer,
                        })
                        total_indexed += 1
                        q_indexed += 1
                        added_in_page += 1
                        if len(batch) >= self.BATCH_SIZE:
                            self._flush_batch(batch)
                        if total_indexed >= max_items or q_indexed >= q_cap:
                            break
                    except Exception:
                        continue

                if added_in_page == 0 or len(products) < batch_size:
                    break
                offset += batch_size
                time.sleep(0.15)

        self._flush_batch(batch)
        duration = time.time() - start_time
        self.db.record_crawl_log("mistertennis", "catalog", total_indexed, duration, session_id=self.current_session_id)
        logger.info(f"[Mister Tennis] Indexed {total_indexed} products in {round(duration, 1)}s.")
        return total_indexed

    def crawl_oliunid(self, max_items: int = 500) -> int:
        """Crawl Oliunìd outdoor, climbing, trail & ski catalog via Clerk API."""
        start_time = time.time()
        logger.info(f"[Oliunìd] Starting catalog crawl (target: {max_items} items)...")
        import json
        batch_size = 50
        total_indexed = 0
        seen_urls = set()
        batch: List[Dict[str, Any]] = []
        queries = [
            "la sportiva", "scarpa", "hoka", "salomon", "patagonia", "montura",
            "dynafit", "salewa", "black diamond", "petzl", "sci", "scarponi",
            "trail running", "trekking", "arrampicata", "giacca", "zaino",
        ]

        for q_idx, q in enumerate(queries):
            if total_indexed >= max_items:
                break
            q_cap = self._bucket_cap(total_indexed, max_items, len(queries) - q_idx)
            q_indexed = 0
            offset = 0
            while total_indexed < max_items and q_indexed < q_cap:
                params = {
                    "key": self.oliunid.clerk_key,
                    "query": q,
                    "limit": batch_size,
                    "offset": offset,
                    "attributes": json.dumps(["name", "price", "list_price", "image", "url", "id", "sku", "categories"]),
                }
                data = self.oliunid._fetch_json(self.oliunid.api_url, params=params)
                if not data or not isinstance(data, dict):
                    break

                products = data.get("product_data", [])
                if not products:
                    break

                added_in_page = 0
                for p in products:
                    try:
                        name = p.get("name")
                        price = self.oliunid.parse_price(p.get("price"))
                        url = p.get("url")
                        if not name or not price or not url or url in seen_urls:
                            continue
                        seen_urls.add(url)

                        orig_price = self.oliunid.parse_price(p.get("list_price"))
                        if orig_price and orig_price <= price:
                            orig_price = None
                        brand = self.normalizer.extract_brand(name, p.get("brand"), url=url)
                        image = p.get("image")
                        pid = str(p.get("id") or p.get("sku") or "") or None
                        gender = self.normalizer.extract_gender(name, url)
                        category = self._detect_category(name, url=url)
                        if category == "non_sport":
                            continue

                        sizes: List[str] = []
                        gallery = [image] if image else []
                        in_stock = True
                        if not self.fast_mode:
                            time.sleep(0.1)
                            pdp = self.oliunid.fetch_pdp_details(url, title=name)
                            if pdp.get("in_stock") is False:
                                in_stock = False
                            if pdp.get("sizes"):
                                sizes = pdp["sizes"]
                            if pdp.get("gallery_images"):
                                gallery = pdp["gallery_images"]
                                if image and image not in gallery:
                                    gallery.append(image)

                        offer = Offer(
                            store_id=self.oliunid.store_id,
                            store_name=self.oliunid.store_name,
                            product_id=pid,
                            title=name,
                            brand=brand,
                            price=price,
                            original_price=orig_price,
                            url=url,
                            image_url=gallery[0] if gallery else image,
                            gallery_images=gallery[:8],
                            available_sizes=sizes,
                            in_stock=in_stock,
                        )
                        cluster_key = self.normalizer.extract_cluster_key(offer)
                        canonical_base, _ = self.normalizer.clean_title(offer.title, brand)
                        canonical = (
                            f"{brand} {canonical_base.title()}"
                            if brand and brand.lower() not in canonical_base.lower()
                            else canonical_base.title()
                        )
                        batch.append({
                            "cluster_key": cluster_key,
                            "canonical_name": canonical,
                            "brand": brand,
                            "category": category,
                            "gender": gender,
                            "offer": offer,
                        })
                        total_indexed += 1
                        q_indexed += 1
                        added_in_page += 1
                        if len(batch) >= self.BATCH_SIZE:
                            self._flush_batch(batch)
                        if total_indexed >= max_items or q_indexed >= q_cap:
                            break
                    except Exception:
                        continue

                if added_in_page == 0 or len(products) < batch_size:
                    break
                offset += batch_size
                time.sleep(0.15)

        self._flush_batch(batch)
        duration = time.time() - start_time
        self.db.record_crawl_log("oliunid", "catalog", total_indexed, duration, session_id=self.current_session_id)
        logger.info(f"[Oliunìd] Indexed {total_indexed} products in {round(duration, 1)}s.")
        return total_indexed

    def crawl_irun(self, max_items: int = 500) -> int:
        """Crawl i-Run Italia electronics & sports-tech catalog with category pagination and search fallback."""
        start_time = time.time()
        logger.info(f"[i-Run] Starting catalog crawl (target: {max_items} items)...")
        cat_urls = [
            "https://www.i-run.it/elettronica/orologi/",
            "https://www.i-run.it/elettronica/fasce-cardiofrequenzimetro/",
            "https://www.i-run.it/elettronica/cuffie-auricolari/",
            "https://www.i-run.it/elettronica/lampade-frontali/",
            "https://www.i-run.it/elettronica/elettrostimolatore/",
            "https://www.i-run.it/elettronica/recupero/",
            "https://www.i-run.it/elettronica/smartband/",
            "https://www.i-run.it/elettronica/bilance-connesse/",
            "https://www.i-run.it/elettronica/cinturini/",
        ]
        total_indexed = 0
        seen_urls = set()
        batch: List[Dict[str, Any]] = []

        def _append_offer(offer: Offer) -> bool:
            nonlocal total_indexed
            if not offer.url or offer.url in seen_urls:
                return False
            seen_urls.add(offer.url)
            brand = self.normalizer.extract_brand(offer.title, offer.brand, url=offer.url)
            offer.brand = brand
            category = self._detect_category(offer.title, url=offer.url)
            if category == "non_sport":
                return False
            if not self.fast_mode and not offer.available_sizes:
                time.sleep(0.12)
                pdp = self.irun.fetch_pdp_details(offer.url, title=offer.title)
                if pdp.get("in_stock") is False:
                    return False
                if pdp.get("sizes"):
                    offer.available_sizes = pdp["sizes"]
                if pdp.get("gallery_images"):
                    merged_g = list(pdp["gallery_images"])
                    if offer.image_url and offer.image_url not in merged_g:
                        merged_g.insert(0, offer.image_url)
                    offer.gallery_images = merged_g[:8]

            cleaned_title, _ = self.normalizer.clean_title(offer.title, brand)
            gender = self.normalizer.extract_gender(offer.title, offer.url)
            cluster_key = self.normalizer.extract_cluster_key(offer)
            canonical = f"{brand} {cleaned_title}".strip() if brand else cleaned_title

            batch.append({
                "cluster_key": cluster_key,
                "canonical_name": canonical,
                "brand": brand,
                "category": category,
                "gender": gender,
                "offer": offer,
            })
            total_indexed += 1
            if len(batch) >= self.BATCH_SIZE:
                self._flush_batch(batch)
            return True

        for cat_idx, base_cat_url in enumerate(cat_urls):
            if total_indexed >= max_items:
                break
            cat_cap = self._bucket_cap(total_indexed, max_items, len(cat_urls) - cat_idx)
            cat_indexed = 0
            page = 1
            while total_indexed < max_items and cat_indexed < cat_cap and page <= 4:
                url = f"{base_cat_url}?page={page}" if page > 1 else base_cat_url
                html = self.irun._fetch_html(url)
                if not html:
                    break
                offers = self.irun.parse_listing_cards(html, limit=80)
                if not offers:
                    break
                added_in_page = 0
                for offer in offers:
                    if _append_offer(offer):
                        cat_indexed += 1
                        added_in_page += 1
                    if total_indexed >= max_items or cat_indexed >= cat_cap:
                        break
                if added_in_page == 0 or len(offers) < 40:
                    break
                page += 1
                time.sleep(0.15)

        if total_indexed < max_items:
            fallback_queries = [
                "garmin forerunner", "garmin fenix", "polar", "suunto",
                "coros", "fascia cardio", "shokz",
            ]
            for q_idx, q in enumerate(fallback_queries):
                if total_indexed >= max_items:
                    break
                q_cap = self._bucket_cap(total_indexed, max_items, len(fallback_queries) - q_idx)
                try:
                    offers = self.irun.search(q, limit=min(max_items - total_indexed, q_cap, 40))
                    for offer in offers:
                        _append_offer(offer)
                        if total_indexed >= max_items:
                            break
                except Exception as e:
                    logger.debug(f"[i-Run] Crawl query '{q}' error: {e}")

        self._flush_batch(batch)
        duration = time.time() - start_time
        self.db.record_crawl_log("irun", "catalog", total_indexed, duration, session_id=self.current_session_id)
        logger.info(f"[i-Run] Indexed {total_indexed} products in {round(duration, 1)}s.")
        return total_indexed

    def crawl_store(
        self,
        store_id: str,
        max_items: int = 500,
        session_id: Optional[str] = None,
        fast_mode: Optional[bool] = None,
    ) -> int:
        """Crawl a specific store by its ID."""
        crawlers = {
            "cisalfa": self.crawl_cisalfa,
            "maxisport": self.crawl_maxisport,
            "misterrunning": self.crawl_misterrunning,
            "nencini": self.crawl_nencini,
            "top4running": self.crawl_top4running,
            "runningwarehouse": self.crawl_runningwarehouse,
            "deporvillage": self.crawl_deporvillage,
            "alltricks": self.crawl_alltricks,
            "decathlon": self.crawl_decathlon,
            "sportler": self.crawl_sportler,
            "nike": self.crawl_nike,
            "adidas": self.crawl_adidas,
            "puma": self.crawl_puma,
            "tradeinn": self.crawl_tradeinn,
            "df_sportspecialist": self.crawl_df_sport,
            "df_sport": self.crawl_df_sport,
            "sportit": self.crawl_sportit,
            "tennis_point": self.crawl_tennis_point,
            "basketballstore": self.crawl_basketballstore,
            "nonsolosport": self.crawl_nonsolosport,
            "intersport": self.crawl_intersport,
            "bshopzone": self.crawl_bshopzone,
            "all4cycling": self.crawl_all4cycling,
            "evolutionbikes": self.crawl_evolutionbikes,
            "irun": self.crawl_irun,
            "mistertennis": self.crawl_mistertennis,
            "oliunid": self.crawl_oliunid,
            "athletic": self.crawl_athletic,
            "animasportiva": self.crawl_animasportiva,
            "pennenteoutdoor": self.crawl_pennenteoutdoor,
            "space23": self.crawl_space23,
            "promstore": self.crawl_promstore,
            "padelproshop": self.crawl_padelproshop,
        }
        crawler_fn = crawlers.get(store_id.lower())
        if not crawler_fn:
            raise ValueError(f"Unknown store_id '{store_id}'. Supported: {list(crawlers.keys())}")
        prev_fast = self.fast_mode
        if fast_mode is not None:
            self.fast_mode = fast_mode
        self.current_session_id = session_id
        try:
            return crawler_fn(max_items=max_items)
        finally:
            self.current_session_id = None
            self.fast_mode = prev_fast

    def run_full_sync(
        self,
        limit_per_store: int = 500,
        stores: Optional[List[str]] = None,
        session_id: Optional[str] = None,
        fast_mode: Optional[bool] = None,
    ) -> Dict[str, Any]:
        """Run crawling across selected or all partner stores and populate the database."""
        start_time = time.time()
        counts: Dict[str, int] = {}
        prev_fast = self.fast_mode
        if fast_mode is not None:
            self.fast_mode = fast_mode
        self.current_session_id = session_id

        all_stores = [
            ("cisalfa", self.crawl_cisalfa),
            ("maxisport", self.crawl_maxisport),
            ("misterrunning", self.crawl_misterrunning),
            ("nencini", self.crawl_nencini),
            ("top4running", self.crawl_top4running),
            ("runningwarehouse", self.crawl_runningwarehouse),
            ("deporvillage", self.crawl_deporvillage),
            ("alltricks", self.crawl_alltricks),
            ("decathlon", self.crawl_decathlon),
            ("sportler", self.crawl_sportler),
            ("nike", self.crawl_nike),
            ("adidas", self.crawl_adidas),
            ("puma", self.crawl_puma),
            ("tradeinn", self.crawl_tradeinn),
            ("df_sportspecialist", self.crawl_df_sport),
            ("sportit", self.crawl_sportit),
            ("tennis_point", self.crawl_tennis_point),
            ("basketballstore", self.crawl_basketballstore),
            ("nonsolosport", self.crawl_nonsolosport),
            ("intersport", self.crawl_intersport),
            ("bshopzone", self.crawl_bshopzone),
            ("all4cycling", self.crawl_all4cycling),
            ("evolutionbikes", self.crawl_evolutionbikes),
            ("irun", self.crawl_irun),
            ("mistertennis", self.crawl_mistertennis),
            ("oliunid", self.crawl_oliunid),
            ("athletic", self.crawl_athletic),
            ("animasportiva", self.crawl_animasportiva),
            ("pennenteoutdoor", self.crawl_pennenteoutdoor),
            ("space23", self.crawl_space23),
            ("promstore", self.crawl_promstore),
            ("padelproshop", self.crawl_padelproshop),
        ]

        target_stores = all_stores
        if stores:
            allowed = {s.lower() for s in stores}
            target_stores = [item for item in all_stores if item[0] in allowed]
        else:
            # Crawl stalest stores first so tail stores (e.g. Shopify partners) never starve on timeouts
            freshness_order = self.db.get_store_freshness_order()
            if freshness_order:
                rank_map = {sid: idx for idx, sid in enumerate(freshness_order)}
                target_stores = sorted(
                    target_stores,
                    key=lambda item: (rank_map.get(item[0], -1), item[0]),
                )

        from concurrent.futures import ThreadPoolExecutor, as_completed
        import threading

        counts_lock = threading.Lock()

        def _run_store(store_id: str, crawl_func):
            try:
                crawled = crawl_func(max_items=limit_per_store)
            except Exception as e:
                logger.error(f"Error during crawl for store '{store_id}': {e}")
                crawled = 0
            with counts_lock:
                counts[store_id] = crawled

        try:
            workers = min(3, max(len(target_stores), 1))
            if workers <= 1:
                for store_id, crawl_func in target_stores:
                    _run_store(store_id, crawl_func)
            else:
                with ThreadPoolExecutor(max_workers=workers) as pool:
                    futures = [pool.submit(_run_store, sid, fn) for sid, fn in target_stores]
                    for fut in as_completed(futures):
                        try:
                            fut.result()
                        except Exception as e:
                            logger.error(f"Store crawl worker error: {e}")
        finally:
            self.current_session_id = None
            self.fast_mode = prev_fast

        elapsed = round(time.time() - start_time, 2)
        stats = self.db.get_stats()

        return {
            "duration_seconds": elapsed,
            "crawled_by_store": counts,
            "total_crawled": sum(counts.values()),
            "catalog_stats": stats
        }
