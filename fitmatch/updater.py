import time
import logging
import threading
import urllib.parse
from concurrent.futures import ThreadPoolExecutor, as_completed
from typing import Dict, Any, List, Optional
from datetime import datetime
from fitmatch.db import Database
from fitmatch.live_refresher import LiveOfferRefresher, _SHOPIFY_STORES, offer_age_hours, parse_iso_datetime
from fitmatch.scrapers.registry import ScraperRegistry
from fitmatch.matcher.normalizer import ProductNormalizer

logger = logging.getLogger("fitmatch.updater")


class PriceUpdater:
    """Automated price monitor and background sync engine for store offers."""

    _instance: Optional["PriceUpdater"] = None

    @classmethod
    def get_instance(cls, db: Optional[Database] = None) -> "PriceUpdater":
        if cls._instance is None:
            cls._instance = PriceUpdater(db=db)
        return cls._instance

    def __init__(self, db: Optional[Database] = None, refresher: Optional[LiveOfferRefresher] = None):
        self.db = db or Database()
        self.registry = ScraperRegistry()
        self.normalizer = ProductNormalizer()
        self._refresher: Optional[LiveOfferRefresher] = refresher
        self._refresher_lock = threading.Lock()
        self._sem_lock = threading.Lock()
        self._store_semaphores: Dict[str, threading.Semaphore] = {}
        self.is_running = False
        self.last_run: Optional[str] = None
        self.last_stats: Dict[str, Any] = {
            "offers_checked": 0,
            "offers_refreshed": 0,
            "prices_updated": 0,
            "price_drops": 0,
            "marked_oos": 0,
            "total_savings": 0.0,
            "duration_seconds": 0.0,
            "timestamp": None,
            "priority_tiers": {},
        }
        self._scheduler_thread: Optional[threading.Thread] = None
        self._stop_scheduler = threading.Event()

    def _get_refresher(self) -> Optional[LiveOfferRefresher]:
        if self._refresher is not None:
            return self._refresher
        if getattr(self.db, "use_supabase", False) and getattr(self.db, "supabase", None):
            with self._refresher_lock:
                if self._refresher is None:
                    self._refresher = LiveOfferRefresher(supabase=self.db.supabase)
            return self._refresher
        return None

    def _get_store_semaphore(self, store_id: str) -> threading.Semaphore:
        sid = (store_id or "").lower().strip() or "_default"
        with self._sem_lock:
            sem = self._store_semaphores.get(sid)
            if sem is None:
                # Cap Shopify concurrency strictly to <=2 to avoid storefront HTTP 429s
                limit = 2 if sid in _SHOPIFY_STORES else 4
                sem = threading.Semaphore(limit)
                self._store_semaphores[sid] = sem
            return sem

    def _fetch_active_offers_for_products(self, product_ids: List[str]) -> Dict[str, List[Dict[str, Any]]]:
        sb = getattr(self.db, "supabase", None)
        if not sb or not product_ids or not getattr(sb, "_request", None):
            return {}

        grouped: Dict[str, List[Dict[str, Any]]] = {}
        clean_ids = [str(pid).strip() for pid in product_ids if pid and str(pid).strip()]
        for i in range(0, len(clean_ids), 25):
            chunk = clean_ids[i : i + 25]
            in_clause = ",".join(urllib.parse.quote(f'"{pid}"', safe="") for pid in chunk)
            res = sb._request(
                f"store_offers?product_id=in.({in_clause})&in_stock=is.true"
                f"&select=id,product_id,store_id,store_name,raw_title,current_price,original_price,"
                f"discount_pct,product_url,image_url,gallery_images,available_sizes,in_stock,last_checked_at"
                f"&limit=500"
            )
            rows = res.get("data") if isinstance(res, dict) else None
            if not isinstance(rows, list):
                continue
            for r in rows:
                if not isinstance(r, dict):
                    continue
                pid = str(r.get("product_id") or "").strip()
                if pid:
                    grouped.setdefault(pid, []).append(r)
        return grouped

    def _refresh_single_product(
        self,
        row: Dict[str, Any],
        search_timeout: float = 14.0,
        prefetched_offers: Optional[List[Dict[str, Any]]] = None,
        stale_hours: int = 24,
    ) -> Dict[str, Any]:
        """Refresh live prices/stock for one product using direct offer URLs (or search fallback in SQLite mode)."""
        refresher = self._get_refresher()
        if refresher is None:
            return self._refresh_single_product_via_search(row, search_timeout=search_timeout)

        prod_id = str(row.get("id") or "").strip()
        tier = row.get("priority_tier") or "catalog_oldest"
        if not prod_id:
            return {
                "checked": 0,
                "offers_refreshed": 0,
                "updated": 0,
                "drops": 0,
                "marked_oos": 0,
                "savings": 0.0,
                "tier": tier,
            }

        offers_refreshed = 0
        updated = 0
        drops = 0
        marked_oos = 0
        savings = 0.0
        min_age = max(1.0, float(stale_hours))

        try:
            candidates = prefetched_offers
            if candidates is None:
                candidates = self._fetch_active_offers_for_products([prod_id]).get(prod_id, [])

            stale_offers = [
                o for o in candidates
                if offer_age_hours(o.get("last_checked_at")) >= min_age
            ]
            # Oldest offers first so tail stores never starve
            stale_offers.sort(
                key=lambda o: (
                    0 if parse_iso_datetime(o.get("last_checked_at")) is None else 1,
                    str(o.get("last_checked_at") or ""),
                    str(o.get("id") or ""),
                )
            )

            for offer_row in stale_offers[:6]:
                sid = str(offer_row.get("store_id") or "").lower().strip()
                sem = self._get_store_semaphore(sid)
                with sem:
                    outcome = refresher.refresh_single_offer(
                        offer_row,
                        persist=True,
                        rotate_unmatched_search=True,
                    )
                if outcome.get("updated"):
                    offers_refreshed += 1
                if outcome.get("price_changed"):
                    updated += 1
                    old_p = outcome.get("old_price")
                    new_p = outcome.get("new_price")
                    if old_p is not None and new_p is not None and new_p < old_p:
                        drops += 1
                        savings += (float(old_p) - float(new_p))
                if outcome.get("marked_oos"):
                    marked_oos += 1
        except Exception as e:
            logger.error(f"[PriceUpdater] Direct refresh error for product '{prod_id}': {e}")
        finally:
            try:
                self.db.touch_product_updated(prod_id)
            except Exception:
                pass

        return {
            "checked": 1,
            "offers_refreshed": offers_refreshed,
            "updated": updated,
            "drops": drops,
            "marked_oos": marked_oos,
            "savings": savings,
            "tier": tier,
        }

    def _refresh_single_product_via_search(self, row: Dict[str, Any], search_timeout: float = 14.0) -> Dict[str, Any]:
        """Legacy search-based refresh fallback for local SQLite mode without Supabase."""
        query = (row.get("canonical_name") or "").strip()
        prod_id = row.get("id")
        tier = row.get("priority_tier") or "catalog_oldest"
        if not query:
            return {"checked": 0, "offers_refreshed": 0, "updated": 0, "drops": 0, "marked_oos": 0, "savings": 0.0, "tier": tier}

        updated = 0
        drops = 0
        savings = 0.0
        try:
            res = self.registry.search_all(
                query=query,
                limit_per_store=2,
                max_workers=12,
                timeout=search_timeout,
            )
            offers = res.get("offers", [])

            batch_items: List[Dict[str, Any]] = []
            for offer in offers:
                try:
                    if not offer.price or offer.price <= 0 or offer.price >= 50000.0:
                        continue
                    off_cat = self.normalizer.detect_article_type(offer.title, url=offer.url)
                    if off_cat == "non_sport":
                        continue
                    cluster_key = self.normalizer.extract_cluster_key(offer)
                    off_brand = self.normalizer.extract_brand(offer.title, offer.brand, url=offer.url)
                    off_gender = self.normalizer.extract_gender(offer.title, offer.url)
                    off_canonical = self.normalizer.build_canonical_display_name(offer.title, off_brand)

                    offer_id = f"{offer.store_id}:{offer.product_id or offer.url}"
                    old_price = self.db.get_offer_price(offer_id)

                    if old_price is not None and old_price > 0 and abs(old_price - offer.price) > 0.01:
                        ratio = offer.price / old_price
                        # Sanity guard: ignore absurd >85% single-refresh swings caused by parsing/ID anomalies
                        if 0.15 <= ratio <= 5.0:
                            updated += 1
                            if offer.price < old_price:
                                drops += 1
                                savings += (old_price - offer.price)

                    batch_items.append({
                        "cluster_key": cluster_key,
                        "canonical_name": off_canonical or query,
                        "brand": off_brand,
                        "category": off_cat,
                        "gender": off_gender,
                        "offer": offer,
                    })
                except Exception as e:
                    logger.debug(f"[PriceUpdater] Prep error for offer: {e}")

            if batch_items:
                try:
                    self.db.upsert_offers_batch(batch_items)
                except Exception as e:
                    logger.debug(f"[PriceUpdater] Batch upsert error for '{query}': {e}")
        except Exception as e:
            logger.error(f"[PriceUpdater] Search error on query '{query}': {e}")
        finally:
            if prod_id:
                try:
                    self.db.touch_product_updated(prod_id)
                except Exception:
                    pass

        return {
            "checked": 1,
            "offers_refreshed": updated,
            "updated": updated,
            "drops": drops,
            "marked_oos": 0,
            "savings": savings,
            "tier": tier,
        }

    def run_update_sync(
        self,
        limit: int = 30,
        priority_deals: bool = True,
        stale_hours: int = 24,
        max_workers: int = 3,
    ) -> Dict[str, Any]:
        """Check prices of prioritized indexed products (wishlist -> visible deals -> oldest) and update price history."""
        if self.is_running:
            return {"status": "busy", "message": "Aggiornamento prezzi già in corso."}

        self.is_running = True
        start_time = time.time()
        checked = 0
        offers_refreshed = 0
        updated = 0
        drops = 0
        marked_oos = 0
        total_savings = 0.0
        tier_counts: Dict[str, int] = {}

        try:
            rows = self.db.get_products_for_update(
                limit=limit,
                priority_deals=priority_deals,
                stale_hours=stale_hours,
            )
            logger.info(
                f"[PriceUpdater] Loaded {len(rows)} products to refresh "
                f"(priority_deals={priority_deals}, stale_hours={stale_hours})."
            )

            offers_by_pid: Dict[str, List[Dict[str, Any]]] = {}
            if self._get_refresher() is not None and rows:
                offers_by_pid = self._fetch_active_offers_for_products(
                    [str(r.get("id")) for r in rows if r.get("id")]
                )

            worker_count = max(1, min(max_workers, len(rows) or 1))
            if worker_count == 1:
                for row in rows:
                    pid = str(row.get("id") or "").strip()
                    stat = self._refresh_single_product(
                        row,
                        prefetched_offers=offers_by_pid.get(pid, []) if offers_by_pid else None,
                        stale_hours=stale_hours,
                    )
                    checked += stat["checked"]
                    offers_refreshed += stat.get("offers_refreshed", 0)
                    updated += stat["updated"]
                    drops += stat["drops"]
                    marked_oos += stat.get("marked_oos", 0)
                    total_savings += stat["savings"]
                    t = stat["tier"]
                    tier_counts[t] = tier_counts.get(t, 0) + stat["checked"]
            else:
                with ThreadPoolExecutor(max_workers=worker_count) as pool:
                    futures = [
                        pool.submit(
                            self._refresh_single_product,
                            row,
                            14.0,
                            offers_by_pid.get(str(row.get("id") or "").strip(), []) if offers_by_pid else None,
                            stale_hours,
                        )
                        for row in rows
                    ]
                    for fut in as_completed(futures):
                        try:
                            stat = fut.result()
                            checked += stat["checked"]
                            offers_refreshed += stat.get("offers_refreshed", 0)
                            updated += stat["updated"]
                            drops += stat["drops"]
                            marked_oos += stat.get("marked_oos", 0)
                            total_savings += stat["savings"]
                            t = stat["tier"]
                            tier_counts[t] = tier_counts.get(t, 0) + stat["checked"]
                        except Exception as e:
                            logger.debug(f"[PriceUpdater] Worker error: {e}")

            elapsed = round(time.time() - start_time, 2)
            now_iso = datetime.now().strftime("%Y-%m-%d %H:%M:%S")

            self.last_run = now_iso
            self.last_stats = {
                "offers_checked": checked,
                "offers_refreshed": offers_refreshed,
                "prices_updated": updated,
                "price_drops": drops,
                "marked_oos": marked_oos,
                "total_savings": round(total_savings, 2),
                "duration_seconds": elapsed,
                "timestamp": now_iso,
                "priority_tiers": tier_counts,
            }

            return {
                "status": "success",
                "message": f"Aggiornamento completato: {checked} prodotti verificati ({offers_refreshed} offerte), {drops} cali di prezzo rilevati.",
                **self.last_stats,
            }
        finally:
            self.is_running = False

    def get_status(self) -> Dict[str, Any]:
        """Return real-time status of the price monitor."""
        return {
            "is_running": self.is_running,
            "last_run": self.last_run,
            "last_stats": self.last_stats,
            "scheduler_active": self._scheduler_thread is not None and self._scheduler_thread.is_alive(),
        }

    def start_scheduler(self, interval_seconds: int = 14400):
        """Start recurring background sync daemon."""
        if self._scheduler_thread and self._scheduler_thread.is_alive():
            return

        self._stop_scheduler.clear()

        def _loop():
            logger.info(f"[PriceUpdater] Periodic scheduler started (interval: {interval_seconds}s).")
            while not self._stop_scheduler.is_set():
                for _ in range(int(interval_seconds)):
                    if self._stop_scheduler.is_set():
                        break
                    time.sleep(1)

                if not self._stop_scheduler.is_set():
                    logger.info("[PriceUpdater] Running scheduled periodic priority price refresh...")
                    self.run_update_sync(limit=35, priority_deals=True)

        self._scheduler_thread = threading.Thread(target=_loop, daemon=True)
        self._scheduler_thread.start()

    def stop_scheduler(self):
        """Stop recurring background sync daemon."""
        self._stop_scheduler.set()
