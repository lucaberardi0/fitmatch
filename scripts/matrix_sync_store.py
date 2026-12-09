#!/usr/bin/env python3
"""
FitMatch GitHub Actions Matrix Store Worker.

Runs an isolated, end-to-end sync slice for a single partner store directly against Supabase:
1. Category-balanced catalog crawl (fast listing mode preserves enriched sizes/galleries via DB trigger).
2. Missing-size & multi-angle gallery PDP enrichment for newly discovered offers of this store.
3. Dead-link / out-of-stock HTTP audit on the stalest active offers of this store.

Designed to run concurrently across 21 GitHub Actions matrix jobs (1 runner per store).
"""

import argparse
import json
import logging
import os
import sys
import time
from typing import Any, Dict, Optional

sys.path.insert(0, os.path.abspath(os.path.join(os.path.dirname(__file__), "..")))

from dotenv import load_dotenv

load_dotenv()

from fitmatch.crawler import CategoryCrawler
from fitmatch.db import Database
from fitmatch.live_refresher import LiveOfferRefresher, _SHOPIFY_STORES
from scripts.enrich_database_sizes import _BLOCKED_PDP_STORES, enrich_sizes_for_store
from scripts.verify_and_purge_offers import verify_and_purge_offers

logging.basicConfig(
    level=logging.INFO,
    format="%(asctime)s [%(levelname)s] %(name)s: %(message)s",
)
logger = logging.getLogger("fitmatch.matrix_store")


def _append_step_summary(markdown: str) -> None:
    summary_path = os.getenv("GITHUB_STEP_SUMMARY")
    if not summary_path:
        return
    try:
        with open(summary_path, "a", encoding="utf-8") as fh:
            fh.write(markdown + "\n")
    except Exception as exc:
        logger.debug(f"Could not write GITHUB_STEP_SUMMARY: {exc}")


def run_store_slice(
    store_id: str,
    limit: int = 800,
    fast_mode: bool = True,
    enrich_limit: int = 60,
    gallery_limit: int = 20,
    verify_limit: int = 50,
    stale_refresh_limit: int = 250,
    stale_min_age_hours: float = 24.0,
    workers: int = 6,
    session_id: Optional[str] = None,
    db: Optional[Database] = None,
) -> Dict[str, Any]:
    """Execute crawl + enrichment + stale price/stock rotation for a single store."""
    clean_store = store_id.lower().strip()
    start_time = time.time()
    database = db or Database()
    crawler = CategoryCrawler(db=database, fast_mode=fast_mode)

    result: Dict[str, Any] = {
        "store_id": clean_store,
        "status": "ok",
        "crawled": 0,
        "enriched_sizes": 0,
        "enriched_galleries": 0,
        "shopify_bulk_updated": 0,
        "shopify_bulk_price_changes": 0,
        "shopify_bulk_marked_oos": 0,
        "stale_checked": 0,
        "stale_updated": 0,
        "stale_price_changes": 0,
        "stale_marked_oos": 0,
        "stale_circuit_broken": False,
        "verified_audited": 0,
        "verified_deleted": 0,
        "verified_marked_oos": 0,
        "duration_seconds": 0.0,
        "errors": [],
    }

    # 1. Category-balanced catalog crawl (skipped when limit <= 0, e.g. sweep-only jobs)
    if limit > 0:
        crawl_start = time.time()
        try:
            crawled = crawler.crawl_store(
                clean_store,
                max_items=limit,
                session_id=session_id,
                fast_mode=fast_mode,
            )
            result["crawled"] = int(crawled or 0)
            logger.info(
                f"[{clean_store}] Catalog crawl finished: {result['crawled']} items "
                f"in {time.time() - crawl_start:.1f}s (fast_mode={fast_mode})."
            )
        except Exception as exc:
            logger.error(f"[{clean_store}] Catalog crawl error: {exc}")
            result["errors"].append(f"crawl: {exc}")
            result["status"] = "error"

        if result["crawled"] == 0 and result["status"] == "ok":
            result["status"] = "warning_zero_items"
            logger.warning(
                f"[{clean_store}] Crawled 0 items — store may be blocking datacenter IPs (WAF/anti-bot) "
                f"or changed markup. Set SCRAPER_PROXY_{clean_store.upper()} if needed."
            )

    # 2. Missing-size enrichment for this store
    if enrich_limit > 0:
        try:
            enriched = enrich_sizes_for_store(
                clean_store,
                limit=enrich_limit,
                max_workers=workers,
            )
            result["enriched_sizes"] = int(enriched or 0)
        except Exception as exc:
            logger.warning(f"[{clean_store}] Size enrichment warning: {exc}")
            result["errors"].append(f"enrich_sizes: {exc}")

    # 3. Multi-angle gallery backfill (skip stores known to block direct PDP HTML fetches)
    if gallery_limit > 0 and clean_store not in _BLOCKED_PDP_STORES:
        try:
            g_count = enrich_sizes_for_store(
                clean_store,
                limit=gallery_limit,
                max_workers=workers,
                galleries_only=True,
            )
            result["enriched_galleries"] = int(g_count or 0)
        except Exception as exc:
            logger.warning(f"[{clean_store}] Gallery enrichment warning: {exc}")
            result["errors"].append(f"enrich_galleries: {exc}")

    # 4. Stale-offer rotation: Shopify bulk JSON sync first (if Shopify), then PDP rotation on oldest active offers
    if stale_refresh_limit > 0:
        refresher = LiveOfferRefresher(supabase=getattr(database, "supabase", None))
        if clean_store in _SHOPIFY_STORES:
            try:
                b_stats = refresher.refresh_shopify_store_bulk(store_id=clean_store)
                result["shopify_bulk_updated"] = int(b_stats.get("updated", 0))
                result["shopify_bulk_price_changes"] = int(b_stats.get("price_changes", 0))
                result["shopify_bulk_marked_oos"] = int(b_stats.get("marked_oos", 0))
                logger.info(
                    f"[{clean_store}] Shopify bulk refresh finished: fetched={b_stats.get('catalog_fetched', 0)}, "
                    f"updated={result['shopify_bulk_updated']}/{b_stats.get('existing_scanned', 0)}, "
                    f"price_changes={result['shopify_bulk_price_changes']}, "
                    f"marked_oos={result['shopify_bulk_marked_oos']}."
                )
            except Exception as exc:
                logger.warning(f"[{clean_store}] Shopify bulk refresh warning: {exc}")
                result["errors"].append(f"shopify_bulk: {exc}")

        try:
            s_stats = refresher.refresh_stale_offers_for_store(
                store_id=clean_store,
                limit=stale_refresh_limit,
                min_age_hours=stale_min_age_hours,
                max_workers=workers,
            )
            result["stale_checked"] = int(s_stats.get("checked", 0))
            result["stale_updated"] = int(s_stats.get("updated", 0))
            result["stale_price_changes"] = int(s_stats.get("price_changes", 0))
            result["stale_marked_oos"] = int(s_stats.get("marked_oos", 0))
            result["stale_circuit_broken"] = bool(s_stats.get("circuit_broken", False))
            if s_stats.get("query_error"):
                result["errors"].append(f"stale_query: {s_stats['query_error']}")
                if limit <= 0:
                    result["status"] = "error"
            logger.info(
                f"[{clean_store}] Stale rotation finished: checked={result['stale_checked']}, "
                f"updated={result['stale_updated']}, price_changes={result['stale_price_changes']}, "
                f"marked_oos={result['stale_marked_oos']}, circuit_broken={result['stale_circuit_broken']}."
            )
        except Exception as exc:
            logger.warning(f"[{clean_store}] Stale rotation warning: {exc}")
            result["errors"].append(f"stale_refresh: {exc}")

    # 5. Dead-link & OOS audit on remaining stalest active offers for this store
    if verify_limit > 0 and clean_store not in _BLOCKED_PDP_STORES:
        try:
            v_stats = verify_and_purge_offers(
                batch_size=min(50, verify_limit),
                max_items=verify_limit,
                execute=True,
                store_id=clean_store,
                touch_live=True,
            )
            result["verified_audited"] = int(v_stats.get("audited", 0))
            result["verified_deleted"] = int(v_stats.get("deleted", 0))
            result["verified_marked_oos"] = int(v_stats.get("marked_oos", 0))
            if v_stats.get("query_error"):
                result["errors"].append(f"verify_query: {v_stats['query_error']}")
        except Exception as exc:
            logger.warning(f"[{clean_store}] Stale offer audit warning: {exc}")
            result["errors"].append(f"verify: {exc}")

    result["duration_seconds"] = round(time.time() - start_time, 2)

    badge = "✅" if result["status"] == "ok" else ("⚠️" if result["status"] == "warning_zero_items" else "❌")
    summary_md = (
        f"### {badge} Store `{clean_store}` ({result['duration_seconds']}s)\n"
        f"- **Crawled:** {result['crawled']} (target {limit}, fast_mode={fast_mode})\n"
        f"- **Enriched:** {result['enriched_sizes']} sizes, {result['enriched_galleries']} galleries\n"
        + (
            f"- **Shopify Bulk Sync:** {result['shopify_bulk_updated']} refreshed, "
            f"{result['shopify_bulk_price_changes']} price changes, {result['shopify_bulk_marked_oos']} marked OOS\n"
            if clean_store in _SHOPIFY_STORES
            else ""
        )
        + f"- **Stale Rotation:** {result['stale_updated']}/{result['stale_checked']} refreshed, "
        f"{result['stale_price_changes']} price changes, {result['stale_marked_oos']} marked OOS"
        + (" (circuit-broken)" if result["stale_circuit_broken"] else "")
        + "\n"
        f"- **Dead-Link Audit:** {result['verified_audited']} checked, "
        f"{result['verified_deleted']} purged, {result['verified_marked_oos']} marked OOS\n"
    )
    if result["errors"]:
        summary_md += f"- **Errors:** `{'; '.join(result['errors'])}`\n"
    _append_step_summary(summary_md)

    return result


def main() -> int:
    parser = argparse.ArgumentParser(description="Run single-store catalog sync, enrichment, and verification.")
    parser.add_argument("--store", required=True, help="Partner store_id to sync (e.g. cisalfa, puma, deporvillage)")
    parser.add_argument("--limit", type=int, default=800, help="Target products to crawl for this store")
    parser.add_argument("--fast", dest="fast", action="store_true", default=True, help="Skip synchronous PDP calls during crawl")
    parser.add_argument("--no-fast", dest="fast", action="store_false", help="Enable synchronous PDP calls during crawl")
    parser.add_argument("--enrich-limit", type=int, default=60, help="Offers missing sizes to enrich for this store")
    parser.add_argument("--gallery-limit", type=int, default=20, help="Active offers to backfill multi-image galleries")
    parser.add_argument("--stale-refresh-limit", type=int, default=250, help="Oldest active DB offers to live-refresh per store")
    parser.add_argument("--stale-min-age-hours", type=float, default=24.0, help="Minimum offer age (hours) before stale rotation")
    parser.add_argument("--verify-limit", type=int, default=50, help="Stalest active offers to verify for 404/OOS")
    parser.add_argument("--workers", type=int, default=6, help="Concurrent worker threads for enrichment")
    parser.add_argument("--session-id", type=str, default=None, help="Parent sync_sessions UUID")
    parser.add_argument("--strict", action="store_true", help="Exit with code 1 if 0 items are crawled")
    args = parser.parse_args()

    res = run_store_slice(
        store_id=args.store,
        limit=args.limit,
        fast_mode=args.fast,
        enrich_limit=args.enrich_limit,
        gallery_limit=args.gallery_limit,
        verify_limit=args.verify_limit,
        stale_refresh_limit=args.stale_refresh_limit,
        stale_min_age_hours=args.stale_min_age_hours,
        workers=args.workers,
        session_id=args.session_id or None,
    )
    print(json.dumps(res, ensure_ascii=False))

    if res["status"] == "error":
        return 1
    if args.strict and res["crawled"] == 0:
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
