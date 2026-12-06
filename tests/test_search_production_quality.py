"""Regression tests for production search taxonomy, brand anti-hijacking, guardrails, and Supabase client purity."""

from fitmatch.matcher.normalizer import ProductNormalizer
from fitmatch.smart_search import QueryProductGuardrail
from fitmatch.supabase_client import SupabaseClient


def test_normalizer_anti_brand_hijack_and_article_type():
    # Siux padel racket must NOT be hijacked as Garmin or gps_watch because of "Fenix"
    siux_title = "Siux Fenix III 12K Carbon Javi Ruiz Racchetta Padel"
    siux_url = "https://www.maxisport.com/siux-fenix-iii-12k-carbon-javi-ruiz-padel.html"
    assert ProductNormalizer.extract_brand(siux_title, url=siux_url) == "Siux"
    assert ProductNormalizer.detect_article_type(siux_title, url=siux_url) == "racket"

    # Under Armour running shoe must NOT be hijacked as Polar or gps_watch because of "Vantage"
    ua_title = "Under Armour Chaussures Charged Vantage 2 Rose Femme"
    ua_url = "https://www.alltricks.fr/F-11923-chaussures-running/P-ua-charged-vantage-2"
    assert ProductNormalizer.extract_brand(ua_title, url=ua_url) == "Under Armour"
    assert ProductNormalizer.detect_article_type(ua_title, url=ua_url) in ("shoes", "running_shoes")

    # Smith Vantage MIPS ski helmet must NOT be hijacked as Polar / gps_watch
    smith_title = "Smith Casco Sci Vantage Mips"
    smith_url = "https://www.sportler.com/it/p/smith-vantage-mips"
    assert ProductNormalizer.extract_brand(smith_title, url=smith_url) == "Smith"
    assert ProductNormalizer.detect_article_type(smith_title, url=smith_url) != "gps_watch"

    # Casio G-Shock fashion watch and Amazfit Helio smart ring must NOT be classified as gps_watch
    assert ProductNormalizer.extract_brand("Casio GMA-S140M-7AER G-Shock") == "Casio"
    assert ProductNormalizer.detect_article_type("Casio GMA-S140M-7AER G-Shock") != "gps_watch"
    assert ProductNormalizer.detect_article_type("Amazfit Anello Connesso Helio Ring") != "gps_watch"

    # Nike Pacer gloves and Adidas Pacer shorts must NOT be hijacked as Polar / gps_watch
    assert ProductNormalizer.extract_brand("Nike Guanti Running Pacer Midweight") == "Nike"
    assert ProductNormalizer.detect_article_type("Nike Guanti Running Pacer Midweight") != "gps_watch"
    assert ProductNormalizer.extract_brand("Adidas Pantaloncini Pacer 3-Stripes") == "Adidas"
    assert ProductNormalizer.detect_article_type("Adidas Pantaloncini Pacer 3-Stripes") != "gps_watch"

    # Brooks England bike saddle must NOT be hijacked as Brooks running shoes
    be_url = "https://www.alltricks.it/brooks-england-b17"
    assert ProductNormalizer.extract_brand("Brooks England Sella B17 Standard", url=be_url) == "Brooks England"
    assert ProductNormalizer.detect_article_type("Brooks England Sella B17 Standard", url=be_url) != "running_shoes"

    # Real Garmin / Coros / Suunto / Polar GPS watches still classify as gps_watch
    assert ProductNormalizer.extract_brand("Garmin Fēnix 8 Solar 47mm") == "Garmin"
    assert ProductNormalizer.detect_article_type("Garmin Fēnix 8 Solar 47mm") == "gps_watch"
    cleaned_fenix, _ = ProductNormalizer.clean_title("Garmin Fēnix 8 Solar 47mm", "Garmin")
    assert "fenix" in cleaned_fenix.lower()
    cleaned_vivo, _ = ProductNormalizer.clean_title("Garmin vívoactive 5", "Garmin")
    assert "vivoactive" in cleaned_vivo.lower()

    # Alpinestars MTB protective gear must NOT be dumped into non_sport
    assert ProductNormalizer.detect_article_type("Alpinestars Ginocchiere MTB Paragon Plus", url="https://www.alltricks.it/mtb-protezioni") != "non_sport"

    # Garden shovel and fishing reel must be rejected as non_sport
    assert ProductNormalizer.detect_article_type("Pala Terra Senza Manico Acciaio") == "non_sport"
    assert ProductNormalizer.detect_article_type("Greys Grepace Pace 3/4 Reel") == "non_sport"


def test_python_guardrail_cross_sport_pollution_and_typos():
    assert QueryProductGuardrail.is_product_compatible(
        {"canonical_name": "Garmin Fenix Iii 12K Carbon Javi", "brand": "Garmin", "category": "gps_watch", "best_price": 174.5},
        "gps_watch",
        "Orologi da corsa",
    ) is False
    assert QueryProductGuardrail.is_product_compatible(
        {"canonical_name": "Amazfit Anello Connesso Helio Ring", "brand": "Amazfit", "category": "gps_watch", "best_price": 159.0},
        "gps_watch",
        "Orologi da corsa",
    ) is False
    assert QueryProductGuardrail.is_product_compatible(
        {"canonical_name": "Casio Gma S140M 7Aer G-Shock", "brand": "Casio", "category": "gps_watch", "best_price": 112.94},
        "gps_watch",
        "Orologi da corsa",
    ) is False
    assert QueryProductGuardrail.is_product_compatible(
        {"canonical_name": "Garmin Forerunner 265", "brand": "Garmin", "category": "gps_watch", "best_price": 299.0},
        "gps_watch",
        "Orologi da corsa",
    ) is True
    assert QueryProductGuardrail.is_product_compatible(
        {"canonical_name": "Puma Evospeed Javelin 11", "brand": "Puma", "category": "shoes", "best_price": 149.0},
        "shoes",
        "Puma Deviate Nitro Elite",
    ) is False
    assert QueryProductGuardrail.is_product_compatible(
        {"canonical_name": "Oakley Maschera Sci Flight Deck", "brand": "Oakley", "category": "eyewear", "best_price": 165.0},
        "eyewear",
        "Occhiali da ciclismo",
    ) is False
    assert QueryProductGuardrail.is_product_compatible(
        {"canonical_name": "Tacx Tappetino Trainer Mat", "brand": "Tacx", "category": "trainer", "best_price": 69.0},
        "smart_trainer",
        "Rullo smart bici",
    ) is False
    assert QueryProductGuardrail.is_product_compatible(
        {"canonical_name": "Tacx Flux 2 Smart", "brand": "Tacx", "category": "trainer", "best_price": 489.0},
        "smart_trainer",
        "Rullo smart bici",
    ) is True

    # Typo normalization synced with Edge Function
    assert "nimbus" in QueryProductGuardrail.normalize_typo_aliases("Asics ninbus 27")
    assert "pegasus" in QueryProductGuardrail.normalize_typo_aliases("Nike pegsus 41")
    assert "forerunner" in QueryProductGuardrail.normalize_typo_aliases("Garmin foreruner 165")
    assert "fenix" in QueryProductGuardrail.normalize_typo_aliases("Garmin Fēnix 8")


def test_supabase_client_category_equivalents_and_oos_filtering():
    # High-precision categories must NOT include broad "gear" bucket that causes cross-category pollution
    for cat in ("gps_watch", "eyewear", "padel", "swim", "nutrition", "cycling"):
        assert "gear" not in SupabaseClient.CATEGORY_EQUIVALENTS.get(cat, []), f"{cat} must not include 'gear'"

    client = SupabaseClient.__new__(SupabaseClient)
    formatted = client._format_product_with_offers({
        "id": "garmin-fr-265",
        "canonical_name": "Garmin Forerunner 265",
        "brand": "Garmin",
        "category": "gps_watch",
        "gender": "Unisex",
        "image_url": "https://example.com/fr265.jpg",
        "store_offers": [
            {"id": "o1", "store_id": "cisalfa", "store_name": "Cisalfa", "current_price": 199.0, "in_stock": False, "product_url": "https://example.com/1"},
            {"id": "o2", "store_id": "decathlon", "store_name": "Decathlon", "current_price": 0.0, "in_stock": True, "product_url": "https://example.com/2"},
            {"id": "o3", "store_id": "misterrunning", "store_name": "Mister Running", "current_price": 259.99, "in_stock": True, "product_url": "https://example.com/3"},
        ],
    })
    assert formatted is not None
    assert len(formatted["offers"]) == 1
    assert formatted["offers"][0]["store_id"] == "misterrunning"
    assert formatted["best_price"] == 259.99
