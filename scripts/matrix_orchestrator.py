#!/usr/bin/env python3
"""
FitMatch GitHub Actions Pipeline Orchestrator.

Subcommands:
  init          Syncs store metadata, resolves matrix store list, opens parent sync_sessions row.
  post-process  Runs reclustering, vector embeddings backfill, PriceDropWatcher, and closes session.
  price-refresh Runs parallel priority price/stock refresh directly on GitHub Actions + PriceDropWatcher.
"""

import argparse
import asyncio
import json
import logging
import os
import sys
import time
from typing import Any, Dict, List, Optional

sys.path.insert(0, os.path.abspath(os.path.join(os.path.dirname(__file__), "..")))

from dotenv import load_dotenv

load_dotenv()

from fitmatch.crawler import CategoryCrawler
from fitmatch.db import Database
from fitmatch.scrapers.registry import ScraperRegistry
from fitmatch.updater import PriceUpdater

logging.basicConfig(
    level=logging.INFO,
    format="%(asctime)s [%(levelname)s] %(name)s: %(message)s",
)
logger = logging.getLogger("fitmatch.matrix_orchestrator")


def _write_github_output(values: Dict[str, Any]) -> None:
    out_path = os.getenv("GITHUB_OUTPUT")
    if not out_path:
        return
    try:
        with open(out_path, "a", encoding="utf-8") as fh:
            for key, val in values.items():
                val_str = json.dumps(val, ensure_ascii=False) if isinstance(val, (dict, list)) else str(val)
                fh.write(f"{key}={val_str}\n")
    except Exception as exc:
        logger.warning(f"Could not write GITHUB_OUTPUT: {exc}")


def _append_step_summary(markdown: str) -> None:
    summary_path = os.getenv("GITHUB_STEP_SUMMARY")
    if not summary_path:
        return
    try:
        with open(summary_path, "a", encoding="utf-8") as fh:
            fh.write(markdown + "\n")
    except Exception as exc:
        logger.debug(f"Could not write GITHUB_STEP_SUMMARY: {exc}")


def resolve_target_stores(stores_arg: str) -> List[str]:
    """Parse 'all' or comma-separated store IDs against the canonical crawler list."""
    raw = (stores_arg or "all").strip().lower()
    if raw in ("", "all"):
        return list(CategoryCrawler.ALL_STORE_IDS)

    aliases = {"df_sport": "df_sportspecialist"}
    valid_set = set(CategoryCrawler.ALL_STORE_IDS)
    resolved: List[str] = []
    for token in raw.split(","):
        sid = aliases.get(token.strip(), token.strip())
        if not sid:
            continue
        if sid not in valid_set:
            raise ValueError(f"Unknown store_id '{sid}'. Valid stores: {CategoryCrawler.ALL_STORE_IDS}")
        if sid not in resolved:
            resolved.append(sid)
    if not resolved:
        raise ValueError("No valid store_ids resolved.")
    return resolved


def cmd_init(args: argparse.Namespace, db: Optional[Database] = None) -> Dict[str, Any]:
    database = db or Database()
    target_stores = resolve_target_stores(args.stores)

    # Ensure stores table reflects all registered scrapers (including Puma, Shopify partners, etc.)
    stores_synced = 0
    try:
        stores_synced = ScraperRegistry().sync_stores_to_database(database)
    except Exception as exc:
        logger.warning(f"Store metadata sync warning: {exc}")

    health = {}
    if database.use_supabase and database.supabase:
        health = database.supabase.get_pipeline_health_snapshot() or {}

    db_size_mb = float(health.get("db_size_mb") or 0.0)
    if db_size_mb >= 470.0:
        logger.warning(
            f"[Storage Guard] Supabase database is at {db_size_mb:.1f} MB / 500 MB free limit! "
            f"Consider upgrading plan or pruning stale offers."
        )

    session_id = database.create_sync_session(
        session_type=args.session_type,
        trigger_source=args.trigger_source,
        metadata={
            "stores": target_stores,
            "limit_per_store": args.limit,
            "db_size_mb_before": db_size_mb,
            "workflow_run_id": os.getenv("GITHUB_RUN_ID"),
        },
    )

    payload = {
        "session_id": session_id or "",
        "stores": target_stores,
        "stores_synced": stores_synced,
        "db_size_mb": db_size_mb,
        "health_before": health,
    }
    _write_github_output({
        "session_id": payload["session_id"],
        "stores_json": target_stores,
        "db_size_mb": db_size_mb,
    })

    logger.info(
        f"[Init] Session={session_id} | Target stores={len(target_stores)} | "
        f"DB size={db_size_mb:.1f} MB"
    )
    print(json.dumps(payload, ensure_ascii=False))
    return payload


def cmd_post_process(args: argparse.Namespace, db: Optional[Database] = None) -> Dict[str, Any]:
    start_time = time.time()
    database = db or Database()

    recluster_status = "skipped"
    embedding_stats: Dict[str, Any] = {"status": "skipped", "processed": 0}
    watcher_stats: Dict[str, Any] = {"status": "skipped"}

    # 1. Safe in-place entity re-clustering across multi-store offers
    if args.recluster:
        try:
            from scripts.recluster_database import analyze_and_recluster

            logger.info("[PostProcess] Starting safe in-place catalog re-clustering...")
            analyze_and_recluster(execute=True)
            recluster_status = "completed"
        except Exception as exc:
            logger.error(f"[PostProcess] Re-clustering error: {exc}")
            recluster_status = f"error: {exc}"

    # 2. Vector embedding backfill for newly discovered active products
    if args.embed_limit > 0:
        if os.getenv("OPENROUTER_API_KEY"):
            try:
                from scripts.generate_embeddings import EmbeddingGenerator

                logger.info(
                    f"[PostProcess] Backfilling embeddings (limit={args.embed_limit}, "
                    f"batch_size={args.embed_batch_size})..."
                )
                gen = EmbeddingGenerator()
                emb_res = gen.run(
                    batch_size=args.embed_batch_size,
                    limit=args.embed_limit,
                    active_only=True,
                )
                embedding_stats = emb_res if isinstance(emb_res, dict) else {"processed": 0}
            except Exception as exc:
                logger.error(f"[PostProcess] Embedding backfill error: {exc}")
                embedding_stats = {"status": "error", "error": str(exc), "processed": 0}
        else:
            logger.info("[PostProcess] OPENROUTER_API_KEY not configured; skipping vector embedding backfill.")
            embedding_stats = {"status": "skipped_no_api_key", "processed": 0}

    # 3. Wishlist price-drop watcher + push alerts
    if args.watch_drops:
        try:
            from fitmatch.price_drop_watcher import PriceDropWatcher

            logger.info("[PostProcess] Running PriceDropWatcher...")
            watcher = PriceDropWatcher()
            watcher_stats = asyncio.run(watcher.run_check(respect_quiet_hours=True))
        except Exception as exc:
            logger.warning(f"[PostProcess] PriceDropWatcher warning: {exc}")
            watcher_stats = {"status": "error", "error": str(exc)}

    # 4. Aggregate per-store crawl_logs for this matrix session
    by_store: Dict[str, int] = {}
    durations_by_store: Dict[str, float] = {}
    if args.session_id and database.use_supabase and database.supabase:
        logs = database.supabase.get_crawl_logs_for_session(args.session_id)
        for row in logs:
            sid = str(row.get("store_id") or "").lower().strip()
            if not sid:
                continue
            by_store[sid] = by_store.get(sid, 0) + int(row.get("items_found") or 0)
            durations_by_store[sid] = round(
                durations_by_store.get(sid, 0.0) + float(row.get("duration_seconds") or 0.0), 2
            )

    total_crawled = sum(by_store.values())
    zero_stores = sorted([sid for sid, cnt in by_store.items() if cnt == 0])

    health_after: Dict[str, Any] = {}
    if database.use_supabase and database.supabase:
        try:
            mv_res = database.supabase.refresh_catalog_mvs()
            logger.info(f"[PostProcess] Materialized views refresh: {mv_res}")
        except Exception as mv_err:
            logger.warning(f"[PostProcess] Materialized views refresh warning: {mv_err}")
        health_after = database.supabase.get_pipeline_health_snapshot() or {}

    post_elapsed = round(time.time() - start_time, 2)
    total_session_elapsed = post_elapsed
    if args.session_id and database.use_supabase and database.supabase:
        try:
            import urllib.parse
            from datetime import datetime, timezone
            from fitmatch.live_refresher import parse_iso_datetime

            q_sid = urllib.parse.quote(str(args.session_id), safe="")
            sess_res = database.supabase._request(f"sync_sessions?id=eq.{q_sid}&select=started_at&limit=1")
            sess_rows = sess_res.get("data") if isinstance(sess_res, dict) else None
            if isinstance(sess_rows, list) and sess_rows:
                started_dt = parse_iso_datetime(sess_rows[0].get("started_at"))
                if started_dt is not None:
                    diff_s = (datetime.now(timezone.utc) - started_dt).total_seconds()
                    if diff_s >= post_elapsed:
                        total_session_elapsed = round(diff_s, 2)
        except Exception as exc:
            logger.debug(f"[PostProcess] Could not resolve session started_at: {exc}")

    if args.session_id:
        database.update_sync_session(
            session_id=args.session_id,
            status="completed",
            duration_seconds=total_session_elapsed,
            total_items_processed=total_crawled,
            total_items_updated=total_crawled,
            store_stats=by_store,
            metadata={
                "recluster": recluster_status,
                "embeddings": embedding_stats,
                "watcher": watcher_stats,
                "zero_item_stores": zero_stores,
                "health_after": health_after,
                "post_process_duration_seconds": post_elapsed,
                "workflow_run_id": os.getenv("GITHUB_RUN_ID"),
            },
        )

    # Render GitHub Step Summary
    lines = [
        "## FitMatch Matrix Catalog Sync Summary",
        "",
        f"- **Session ID:** `{args.session_id or 'standalone'}`",
        f"- **Total Crawled Across Matrix:** **{total_crawled}** offers across **{len(by_store)}** stores",
        f"- **Re-clustering:** `{recluster_status}`",
        f"- **Embeddings Generated:** `{embedding_stats.get('processed', 0)}`",
        f"- **PriceDropWatcher:** scanned `{watcher_stats.get('wishlist_items_scanned', 0)}`, "
        f"drops `{watcher_stats.get('drops_detected', 0)}`",
    ]
    if health_after:
        total_off = max(1, int(health_after.get("total_offers") or 1))
        chk24 = int(health_after.get("offers_checked_24h") or 0)
        chk7d = int(health_after.get("offers_checked_7d") or 0)
        db_mb = float(health_after.get("db_size_mb") or 0.0)
        lines.extend([
            f"- **DB Storage:** `{db_mb:.1f} MB / 500 MB`" + (" ⚠️ NEAR LIMIT" if db_mb >= 470 else ""),
            f"- **Catalog Freshness:** `{chk24}/{total_off}` ({chk24 * 100.0 / total_off:.1f}%) in 24h | "
            f"`{chk7d}/{total_off}` ({chk7d * 100.0 / total_off:.1f}%) in 7d",
        ])
    if zero_stores:
        lines.append(f"- **⚠️ Zero-Item Stores (possible WAF/anti-bot):** `{', '.join(zero_stores)}`")

    if by_store:
        lines.extend(["", "| Store | Items Crawled | Duration (s) | Status |", "| :--- | ---: | ---: | :--- |"])
        for sid in sorted(by_store.keys()):
            cnt = by_store[sid]
            dur = durations_by_store.get(sid, 0.0)
            st = "✅ OK" if cnt > 0 else "⚠️ 0 items (WAF?)"
            lines.append(f"| `{sid}` | {cnt} | {dur:.1f} | {st} |")

    _append_step_summary("\n".join(lines))

    result = {
        "session_id": args.session_id,
        "total_crawled": total_crawled,
        "by_store": by_store,
        "zero_item_stores": zero_stores,
        "recluster": recluster_status,
        "embeddings": embedding_stats,
        "watcher": watcher_stats,
        "health_after": health_after,
        "post_process_duration_seconds": post_elapsed,
        "total_session_duration_seconds": total_session_elapsed,
    }
    print(json.dumps(result, ensure_ascii=False))
    return result


def cmd_price_refresh(args: argparse.Namespace, db: Optional[Database] = None) -> Dict[str, Any]:
    start_time = time.time()
    database = db or Database()
    updater = PriceUpdater(db=database)

    session_id = database.create_sync_session(
        session_type="price_refresh",
        trigger_source=args.trigger_source,
        metadata={
            "limit": args.limit,
            "workers": args.workers,
            "stale_hours": args.stale_hours,
            "priority_deals": args.priority_deals,
            "workflow_run_id": os.getenv("GITHUB_RUN_ID"),
        },
    )

    try:
        res = updater.run_update_sync(
            limit=args.limit,
            priority_deals=args.priority_deals,
            stale_hours=args.stale_hours,
            max_workers=args.workers,
        )
        res_status = res.get("status", "success")

        watcher_stats: Dict[str, Any] = {"status": "skipped"}
        if args.watch_drops:
            try:
                from fitmatch.price_drop_watcher import PriceDropWatcher

                watcher = PriceDropWatcher()
                watcher_stats = asyncio.run(watcher.run_check(respect_quiet_hours=True))
            except Exception as w_err:
                logger.warning(f"[PriceRefresh] PriceDropWatcher warning: {w_err}")
                watcher_stats = {"status": "error", "error": str(w_err)}

        purge_stats: Dict[str, Any] = {}
        if args.verify_limit > 0:
            try:
                from scripts.verify_and_purge_offers import verify_and_purge_offers

                purge_stats = verify_and_purge_offers(
                    batch_size=min(50, args.verify_limit),
                    max_items=args.verify_limit,
                    execute=True,
                    touch_live=True,
                )
            except Exception as v_err:
                logger.warning(f"[PriceRefresh] Stale audit warning: {v_err}")

        elapsed = round(time.time() - start_time, 2)
        offers_checked = int(res.get("offers_checked", 0))
        prices_updated = int(res.get("prices_updated", 0))
        price_drops = int(res.get("price_drops", 0))
        total_savings = float(res.get("total_savings", 0.0))

        if session_id:
            database.update_sync_session(
                session_id=session_id,
                status="completed" if res_status == "success" else "failed",
                duration_seconds=elapsed,
                total_items_processed=offers_checked,
                total_items_updated=prices_updated,
                total_price_drops=price_drops,
                store_stats={"total_savings": total_savings},
                error_message=None if res_status == "success" else res.get("message"),
                metadata={
                    "limit": args.limit,
                    "workers": args.workers,
                    "priority_tiers": res.get("priority_tiers", {}),
                    "watcher": watcher_stats,
                    "purge": purge_stats,
                },
            )

        if database.use_supabase and database.supabase:
            try:
                from fitmatch.coupons import AwinCouponSyncer

                coupon_syncer = AwinCouponSyncer()
                if coupon_syncer.is_configured:
                    c_res = coupon_syncer.sync_all(database)
                    logger.info(f"[PriceRefresh] Awin coupon sync: {c_res}")
            except Exception as c_err:
                logger.warning(f"[PriceRefresh] Coupon sync warning: {c_err}")

            try:
                mv_res = database.supabase.refresh_catalog_mvs()
                logger.info(f"[PriceRefresh] Materialized views refresh: {mv_res}")
            except Exception as mv_err:
                logger.warning(f"[PriceRefresh] Materialized views refresh warning: {mv_err}")

        safe_watcher = {
            "wishlist_items_scanned": watcher_stats.get("wishlist_items_scanned", 0),
            "drops_detected": watcher_stats.get("drops_detected", 0),
            "notifications_dispatched": watcher_stats.get("notifications_dispatched", 0),
            "devices_notified": watcher_stats.get("devices_notified", 0),
        }
        summary_md = (
            "## FitMatch Priority Price & Stock Refresh\n\n"
            f"- **Session ID:** `{session_id}`\n"
            f"- **Products Checked:** {offers_checked} (target {args.limit}, workers={args.workers})\n"
            f"- **Prices Updated:** {prices_updated} | **Price Drops:** {price_drops} (€{total_savings:.2f} total savings)\n"
            f"- **Priority Tiers:** `{json.dumps(res.get('priority_tiers', {}))}`\n"
            f"- **PriceDropWatcher:** `{json.dumps(safe_watcher)}`\n"
            f"- **Stale Audit:** `{json.dumps(purge_stats)}`\n"
            f"- **Duration:** {elapsed}s\n"
        )
        _append_step_summary(summary_md)

        out = {
            "session_id": session_id,
            "status": res_status,
            "offers_checked": offers_checked,
            "prices_updated": prices_updated,
            "price_drops": price_drops,
            "total_savings": total_savings,
            "watcher": safe_watcher,
            "purge": purge_stats,
            "duration_seconds": elapsed,
        }
        print(json.dumps(out, ensure_ascii=False))
        return out
    except Exception as exc:
        elapsed = round(time.time() - start_time, 2)
        if session_id:
            database.update_sync_session(
                session_id=session_id,
                status="failed",
                duration_seconds=elapsed,
                error_message=str(exc),
            )
        raise


def cmd_sync_coupons(args: argparse.Namespace, db: Optional[Database] = None) -> Dict[str, Any]:
    """Synchronize partner coupons/promotions from Awin Publisher API into Supabase."""
    database = db or Database()
    from fitmatch.coupons import AwinCouponSyncer

    syncer = AwinCouponSyncer()
    result = syncer.sync_all(database)
    _append_step_summary(
        "## FitMatch Partner Coupons Sync (Awin)\n\n"
        f"- **Result:** `{json.dumps(result, ensure_ascii=False)}`\n"
    )
    print(json.dumps(result, ensure_ascii=False))
    return result


def main() -> int:
    parser = argparse.ArgumentParser(description="FitMatch GitHub Actions Matrix Orchestrator")
    sub = parser.add_subparsers(dest="command", required=True)

    p_init = sub.add_parser("init", help="Open parent sync session and emit target store matrix")
    p_init.add_argument("--session-type", default="discovery")
    p_init.add_argument("--trigger-source", default="github_actions_matrix")
    p_init.add_argument("--stores", default="all", help="'all' or comma-separated store IDs")
    p_init.add_argument("--limit", type=int, default=800)

    p_post = sub.add_parser("post-process", help="Recluster, embed, run PriceDropWatcher, close session")
    p_post.add_argument("--session-id", default=None)
    p_post.add_argument("--recluster", dest="recluster", action="store_true", default=True)
    p_post.add_argument("--no-recluster", dest="recluster", action="store_false")
    p_post.add_argument("--embed-limit", type=int, default=500)
    p_post.add_argument("--embed-batch-size", type=int, default=50)
    p_post.add_argument("--watch-drops", dest="watch_drops", action="store_true", default=True)
    p_post.add_argument("--no-watch-drops", dest="watch_drops", action="store_false")

    p_ref = sub.add_parser("price-refresh", help="Run priority price refresh directly on GitHub Actions")
    p_ref.add_argument("--limit", type=int, default=120)
    p_ref.add_argument("--workers", type=int, default=6)
    p_ref.add_argument("--stale-hours", type=int, default=18)
    p_ref.add_argument("--priority-deals", dest="priority_deals", action="store_true", default=True)
    p_ref.add_argument("--no-priority-deals", dest="priority_deals", action="store_false")
    p_ref.add_argument("--watch-drops", dest="watch_drops", action="store_true", default=True)
    p_ref.add_argument("--no-watch-drops", dest="watch_drops", action="store_false")
    p_ref.add_argument("--verify-limit", type=int, default=80)
    p_ref.add_argument("--trigger-source", default="github_actions_refresh")

    sub.add_parser("sync-coupons", help="Sync active and upcoming Awin partner coupons")

    args = parser.parse_args()
    if args.command == "init":
        cmd_init(args)
    elif args.command == "post-process":
        cmd_post_process(args)
    elif args.command == "price-refresh":
        cmd_price_refresh(args)
    elif args.command == "sync-coupons":
        cmd_sync_coupons(args)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
