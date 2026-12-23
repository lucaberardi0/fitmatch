#!/usr/bin/env python3
"""
Live regression evaluation suite for FitMatch Search V2 (smart-search Edge Function).
Tests 12 tricky real-world queries: polysemy, multi-turn corrections, exact missing SKUs,
comparisons, price/size filters, accessories, and strict zero-hallucination gating.
"""

import json
import os
import ssl
import sys
import time
import urllib.request
from typing import Any, Dict, List, Optional
import certifi
from dotenv import load_dotenv

load_dotenv()
SSL_CTX = ssl.create_default_context(cafile=certifi.where())

EDGE_URL = "https://goopfdvnqhdmsoutkldp.supabase.co/functions/v1/smart-search"
ANON_KEY = os.getenv("SUPABASE_KEY") or "eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZSIsInJlZiI6Imdvb3BmZHZucWhkbXNvdXRrbGRwIiwicm9sZSI6ImFub24iLCJpYXQiOjE3OTM1MzA3MzIsImV4cCI6MjEwOTEwNjczMn0.iXpBGsAORT0-1oFtQh-PAmgfwkGRVTyekalZoS2_Zyo"


def call_search(payload: Dict[str, Any], timeout: int = 35) -> tuple[Dict[str, Any], float]:
    body = dict(payload)
    body["no_cache"] = True
    req = urllib.request.Request(
        EDGE_URL,
        data=json.dumps(body).encode("utf-8"),
        headers={
            "Authorization": f"Bearer {ANON_KEY}",
            "apikey": ANON_KEY,
            "Content-Type": "application/json",
        },
        method="POST",
    )
    t0 = time.time()
    with urllib.request.urlopen(req, context=SSL_CTX, timeout=timeout) as resp:
        data = json.loads(resp.read().decode("utf-8"))
    return data, time.time() - t0


def names_of(resp: Dict[str, Any]) -> List[str]:
    return [str(r.get("canonical_name") or "") for r in (resp.get("results") or [])]


def has_any(text: str, terms: List[str]) -> Optional[str]:
    low = text.lower()
    for t in terms:
        if t.lower() in low:
            return t
    return None


TESTS = [
    {
        "id": 1,
        "name": "Cuffia per la piscina uomo (polysemy)",
        "payload": {"q": "Cuffia per la piscina uomo"},
        "min_results": 2,
        "must_not_contain": ["shokz", "openrun", "openswim", "openfit", "suunto", "sterzo", "chris king", "novablast", "pegasus", "costume", "boxer"],
        "must_contain_any_in_top": ["cuffia", "nuoto", "piscina", "swim", "cap", "arena", "speedo", "adidas", "aquarapid", "energetics", "buddyswim", "zone3"],
    },
    {
        "id": 2,
        "name": "Multi-turn correction (wrong Shokz -> cuffia testa)",
        "payload": {
            "q": "Intendo cuffia per coprire la testa",
            "context_query": "Cuffia per la piscina uomo",
            "context_state": {
                "subject_query": "Cuffia per la piscina uomo",
                "last_query": "Cuffia per la piscina uomo",
                "gender": "Uomo",
                "recommended_models": ["Shokz Openrun Pro 2", "Suunto Spark", "Shokz Opendots 2"],
            },
        },
        "min_results": 1,
        "must_not_contain": ["shokz", "openrun", "opendots", "suunto", "novablast", "pegasus", "clifton", "ghost", "sterzo", "bucket hat"],
        "must_contain_any_in_top": ["cuffia", "nuoto", "piscina", "swim", "cappello", "berretto", "cap", "beanie", "arena", "speedo"],
    },
    {
        "id": 3,
        "name": "Cuffie a conduzione ossea per correre (audio)",
        "payload": {"q": "Cuffie a conduzione ossea per correre"},
        "min_results": 1,
        "must_not_contain": ["piscina", "silicone", "arena cuffia", "speedo cuffia", "novablast", "sterzo", "ultrafly", "trail"],
        "must_contain_any_in_top": ["shokz", "openrun", "openfit", "openswim", "suunto", "wing", "sonic", "spark", "auricolari", "cuffie", "cuffia"],
    },
    {
        "id": 4,
        "name": "Fascia cardio per Garmin (sensor)",
        "payload": {"q": "Fascia cardio per Garmin"},
        "min_results": 1,
        "must_not_contain": ["headband", "fascia testa", "novablast", "pegasus"],
        "must_contain_any_in_top": ["hrm", "cardio", "polar h", "sensore", "heart", "fascia", "coros"],
    },
    {
        "id": 5,
        "name": "Fascia per la testa running (headband)",
        "payload": {"q": "Fascia per la testa running"},
        "min_results": 1,
        "must_not_contain": ["hrm", "cardio", "polar h10", "polar h9", "toracica", "novablast"],
        "must_contain_any_in_top": ["headband", "fascia", "band", "sudore", "capelli"],
    },
    {
        "id": 6,
        "name": "Occhialini nuoto specchiati (goggles)",
        "payload": {"q": "Occhialini nuoto specchiati"},
        "min_results": 1,
        "must_not_contain": ["oakley sutro", "radar ev", "ciclismo", "novablast"],
        "must_contain_any_in_top": ["occhialin", "goggle", "cobra", "arena", "speedo", "nuoto", "swim", "mirror", "specchiat"],
    },
    {
        "id": 7,
        "name": "Scarpe running uomo <= 120€ taglia 43",
        "payload": {"q": "Scarpe running uomo sotto 120 euro taglia 43"},
        "min_results": 1,
        "max_price": 120.05,
        "must_not_contain": ["cuffia", "occhialini", "borraccia", "racchetta", "chiodata", "handball"],
        "must_contain_any_in_top": [],
    },
    {
        "id": 8,
        "name": "Confronto Nike Pegasus 41 vs Asics Novablast 5",
        "payload": {"q": "Confronto Nike Pegasus 41 vs Asics Novablast 5"},
        "min_results": 2,
        "must_not_contain": [],
        "must_contain_any_in_top": ["pegasus", "novablast"],
        "require_both_in_results": ["pegasus", "novablast"],
    },
    {
        "id": 9,
        "name": "Fake SKU: Scarpe NASA Turbo 9000 (0 results!)",
        "payload": {"q": "Scarpe NASA Turbo 9000"},
        "exact_zero": True,
    },
    {
        "id": 10,
        "name": "Racchetta da padel controllo sotto 180 euro",
        "payload": {"q": "Racchetta da padel controllo sotto 180 euro"},
        "min_results": 1,
        "max_price": 180.05,
        "must_not_contain": ["novablast", "pegasus", "cuffia", "scarpe"],
        "must_contain_any_in_top": ["padel", "pala", "racchetta", "bullpadel", "nox", "head", "babolat", "siux", "wilson", "adidas"],
    },
    {
        "id": 11,
        "name": "Borraccia morbida trail 500ml",
        "payload": {"q": "Borraccia morbida trail 500ml"},
        "min_results": 1,
        "must_not_contain": ["novablast", "pegasus", "clifton", "ghost", "cuffia"],
        "must_contain_any_in_top": ["flask", "borraccia", "soft", "salomon", "hydrapak", "500", "fiaschetta", "bottiglia"],
    },
    {
        "id": 12,
        "name": "Guanti da palestra",
        "payload": {"q": "Guanti da palestra"},
        "min_results": 1,
        "must_not_contain": ["novablast", "pegasus", "portiere", "sci ", "snow"],
        "must_contain_any_in_top": ["guant", "glove", "fitness", "palestra", "training", "gym", "nike", "under armour", "reebok", "adidas"],
    },
    {
        "id": 13,
        "name": "Nike long sleeve Acg (no phantom Taglia S / Unisex)",
        "payload": {"q": "Nike long sleeve Acg", "preferred_size": "42.5", "preferred_gender": "uomo"},
        "min_results": 1,
        "must_not_contain": ["supernova", "pegasus", "bw army"],
        "must_contain_any_in_top": ["acg"],
        "forbidden_chips": ["Taglia S", "Taglia 42.5", "Unisex", "Uomo"],
    },
    {
        "id": 14,
        "name": "Adidas bw army (no phantom Taglia 42.5)",
        "payload": {"q": "Adidas bw army", "preferred_size": "42.5", "preferred_gender": "uomo"},
        "min_results": 1,
        "must_not_contain": ["supernova", "questar", "sprintstar"],
        "must_contain_any_in_top": ["bw army"],
        "forbidden_chips": ["Taglia 42.5", "Uomo"],
    },
    {
        "id": 15,
        "name": "Adidas be army (typo -> Adidas BW Army)",
        "payload": {"q": "Adidas be army", "preferred_size": "42.5", "preferred_gender": "uomo"},
        "min_results": 1,
        "must_not_contain": ["supernova", "questar", "sprintstar"],
        "must_contain_any_in_top": ["bw army"],
        "forbidden_chips": ["Taglia 42.5"],
    },
]


def main():
    passed = 0
    failed = 0
    print(f"Running {len(TESTS)} live Search V2 evaluation queries against {EDGE_URL}\n")

    for t in TESTS:
        tid = t["id"]
        tname = t["name"]
        try:
            resp, dt = call_search(t["payload"])
        except Exception as e:
            print(f"[FAIL] #{tid} {tname} — HTTP/error: {e}")
            failed += 1
            continue

        prods = resp.get("results") or []
        names = names_of(resp)
        src = (resp.get("intent") or {}).get("source")
        summary = (resp.get("conversational_summary") or "").replace("\n", " ")[:140]
        errs: List[str] = []

        if src != "supabase_edge_v4_judge":
            errs.append(f"unexpected source={src}")

        if t.get("exact_zero"):
            if len(prods) != 0:
                errs.append(f"expected 0 results, got {len(prods)}: {names[:4]}")
        else:
            if len(prods) < t.get("min_results", 1):
                errs.append(f"expected >= {t['min_results']} results, got {len(prods)}")

            for n in names:
                bad = has_any(n, t.get("must_not_contain", []))
                if bad:
                    errs.append(f"forbidden match '{bad}' in '{n}'")
                    break

            any_terms = t.get("must_contain_any_in_top", [])
            if any_terms and names:
                top_joined = " | ".join(names[:3]).lower()
                if not any(term.lower() in top_joined for term in any_terms):
                    errs.append(f"top 3 lack expected terms {any_terms[:4]}: {names[:3]}")

            both_terms = t.get("require_both_in_results", [])
            if both_terms:
                all_joined = " | ".join(names).lower()
                for bt in both_terms:
                    if bt.lower() not in all_joined:
                        errs.append(f"missing '{bt}' in comparison results: {names[:6]}")

            if "max_price" in t:
                mp = t["max_price"]
                for p in prods:
                    bp = p.get("best_price")
                    if bp is not None and float(bp) > mp:
                        errs.append(f"price {bp} > {mp} on '{p.get('canonical_name')}'")
                        break

            forbidden_chips = t.get("forbidden_chips", [])
            if forbidden_chips:
                chip_labels = [str(c.get("label") or "") for c in (resp.get("chips") or [])]
                for fc in forbidden_chips:
                    if any(fc.lower() == cl.lower() for cl in chip_labels):
                        errs.append(f"forbidden chip '{fc}' present in {chip_labels}")

        if errs:
            failed += 1
            print(f"[FAIL] #{tid:02d} ({dt:.2f}s) {tname}")
            for e in errs:
                print(f"       -> {e}")
            print(f"       Top: {names[:4]}")
            print(f"       Sum: {summary}")
        else:
            passed += 1
            print(f"[PASS] #{tid:02d} ({dt:.2f}s) {tname} — {len(prods)} res | top: {names[:3]}")

    print(f"\nSUMMARY: {passed}/{len(TESTS)} PASSED, {failed} FAILED")
    sys.exit(0 if failed == 0 else 1)


if __name__ == "__main__":
    main()
