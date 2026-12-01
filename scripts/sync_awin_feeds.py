#!/usr/bin/env python3
"""
FitMatch Awin Official Product Feed Sync CLI.

Auto-discovers all joined Italian Awin advertisers via `AWIN_DATAFEED_API_KEY`,
streams their official CSV/CSV.GZ feeds, collapses per-size rows into canonical
offers with normalized `available_sizes`, and upserts them into Supabase.

Safe no-op (exit 0) when `AWIN_DATAFEED_API_KEY` is not yet configured.
"""

import argparse
import json
import logging
import os
import sys
from typing import List, Optional

sys.path.insert(0, os.path.abspath(os.path.join(os.path.dirname(__file__), "..")))

from dotenv import load_dotenv

load_dotenv()

from fitmatch.awin_feed_importer import AwinFeedImporter

logging.basicConfig(
    level=logging.INFO,
    format="%(asctime)s [%(levelname)s] %(name)s: %(message)s",
)
logger = logging.getLogger("fitmatch.sync_awin")


def _append_step_summary(markdown: str) -> None:
    summary_path = os.getenv("GITHUB_STEP_SUMMARY")
    if not summary_path:
        return
    try:
        with open(summary_path, "a", encoding="utf-8") as fh:
            fh.write(markdown + "\n")
    except Exception as exc:
        logger.debug(f"Could not write GITHUB_STEP_SUMMARY: {exc}")


def main() -> int:
    parser = argparse.ArgumentParser(description="Sync official Awin product datafeeds into FitMatch.")
    parser.add_argument(
        "--stores",
        type=str,
        default="all",
        help="Target stores ('all' or comma-separated IDs e.g. cisalfa,nike,adidas,bstn,footpatrol)",
    )
    parser.add_argument(
        "--limit-per-store",
        type=int,
        default=1500,
        help="Max balanced canonical products to upsert per Awin advertiser (0 skips sync)",
    )
    parser.add_argument("--session-id", type=str, default=None, help="Parent sync_sessions UUID")
    parser.add_argument("--dry-run", action="store_true", help="Only list joined feeds & Merchant IDs without writing to DB")
    args = parser.parse_args()

    if args.limit_per_store <= 0:
        logger.info("[AwinSync] Skipped (limit-per-store <= 0).")
        print(json.dumps({"status": "skipped_limit_zero"}))
        return 0

    api_key = os.getenv("AWIN_DATAFEED_API_KEY", "").strip()
    if not api_key:
        logger.info("[AwinSync] AWIN_DATAFEED_API_KEY secret not set — skipping official Awin feed sync.")
        _append_step_summary(
            "### ℹ️ Awin Official Product Feeds\n"
            "- Skipped because `AWIN_DATAFEED_API_KEY` is not yet configured in repository secrets.\n"
        )
        print(json.dumps({"status": "skipped_no_api_key"}))
        return 0

    target_stores: Optional[List[str]] = None
    if args.stores and args.stores.strip().lower() != "all":
        target_stores = [s.strip().lower() for s in args.stores.split(",") if s.strip()]

    importer = AwinFeedImporter(
        api_key=api_key,
        publisher_id=os.getenv("AWIN_PUBLISHER_ID", "").strip(),
    )

    if args.dry_run:
        feeds = importer.fetch_joined_feeds(target_stores=target_stores)
        payload = [
            {
                "store_id": f.store_id,
                "advertiser_id": f.advertiser_id,
                "advertiser_name": f.advertiser_name,
                "product_count": f.product_count,
                "language": f.language,
                "primary_region": f.primary_region,
                "last_imported": f.last_imported,
            }
            for f in feeds
        ]
        print(json.dumps({"status": "dry_run", "feeds": payload}, ensure_ascii=False, indent=2))
        return 0

    result = importer.sync_all_joined_feeds(
        target_stores=target_stores,
        max_items_per_store=args.limit_per_store,
        session_id=args.session_id or None,
    )

    lines = [
        "### 🟢 Awin Official Product Feeds Sync",
        f"- **Feeds discovered:** {result.get('feeds_discovered', 0)}",
        f"- **Total offers upserted:** {result.get('total_indexed', 0)} ({result.get('duration_seconds', 0)}s)",
        "",
        "| Store | MID | Feed Rows | Grouped | Backfilled (+Sizes) | Indexed | Duration |",
        "|---|---:|---:|---:|---:|---:|---:|",
    ]
    for st in result.get("stores") or []:
        lines.append(
            f"| `{st.get('store_id')}` | `{st.get('advertiser_id')}` | "
            f"{st.get('rows_read', 0)} | {st.get('grouped_unique', 0)} | "
            f"{st.get('existing_updated', 0)} (+{st.get('existing_sizes_filled', 0)}) | "
            f"{st.get('indexed', 0)} | {st.get('duration_seconds', 0)}s |"
        )
    _append_step_summary("\n".join(lines) + "\n")
    print(json.dumps(result, ensure_ascii=False))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
