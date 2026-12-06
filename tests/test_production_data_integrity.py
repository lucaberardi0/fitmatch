"""Regression tests verifying 100% real, uncorrupted product & store data across all FitMatch scrapers and pipelines."""

from unittest.mock import MagicMock, patch

from fitmatch.affiliate import STORE_DOMAIN_TO_ID
from fitmatch.awin_feed_importer import AwinFeedImporter, _resolve_canonical_offer_product_id
from fitmatch.db import Database
from fitmatch.live_refresher import _is_category_redirect
from fitmatch.matcher.normalizer import ProductNormalizer
from fitmatch.models import Offer, clean_image_url, normalize_sizes
from fitmatch.scrapers.alltricks import AlltricksScraper
from fitmatch.scrapers.base import BaseScraper
from fitmatch.scrapers.decathlon import DecathlonScraper
from fitmatch.scrapers.deporvillage import DeporvillageScraper
from fitmatch.scrapers.df_sport import DFSportScraper
from fitmatch.scrapers.misterrunning import MisterRunningScraper
from fitmatch.scrapers.nencini import NenciniSportScraper
from fitmatch.scrapers.nike import NikeScraper
from fitmatch.scrapers.runningwarehouse import RunningWarehouseScraper
from fitmatch.scrapers.shopify_stores import BasketballStoreScraper, IntersportScraper
from fitmatch.scrapers.top4running import Top4RunningScraper
from fitmatch.scrapers.tradeinn import TradeinnScraper
from fitmatch.supabase_client import STORE_METADATA, SupabaseClient


def test_top4running_canonical_url_and_stable_id():
    scraper = Top4RunningScraper()
    hit = {
        "type": "item",
        "url": "im2541-600",
        "attributes": {
            "title": "Pegasus Plus 2",
            "brand": ["Nike"],
            "price_amount": 135.9,
            "price_old_amount": 169.99,
            "item_group_id": ["im2541-600"],
            "producer_id": ["1"],
            "id": ["457163001", "457163002"],
            "web_url": [
                "https://top4running.it/p/nike-pegasus-plus-2-running-shoe-im2541-600?size=46&utm_source=test",
            ],
            "image_link": "https://i1.t4s.cz/products/im2541-600/img.png",
            "sizes_eu": ["42", "43"],
            "availability": 1,
        },
    }
    broken_hit = {
        "type": "item",
        "url": "bare-code-only",
        "attributes": {
            "title": "Missing Web URL",
            "price_amount": 99.0,
        },
    }
    with patch.object(scraper, "_fetch_json", return_value={"results": {"hits": [hit, broken_hit]}}):
        offers = scraper.search("nike pegasus", limit=5)

    assert len(offers) == 1
    assert offers[0].url == "https://top4running.it/p/nike-pegasus-plus-2-running-shoe-im2541-600"
    assert offers[0].product_id == "im2541-600"
    assert offers[0].original_price == 169.99

    # PDP old-price selector `.price-info-rec_price`
    pdp_html = """
    <html><body>
      <script type="application/ld+json">
        {"@type":"Product","offers":{"@type":"Offer","price":"135.9","availability":"http://schema.org/InStock"}}
      </script>
      <span class="price-info-rec_price">€169,99</span>
    </body></html>
    """
    with patch.object(scraper, "_fetch_html", return_value=pdp_html):
        det = scraper.fetch_pdp_details(offers[0].url)
    assert det["price"] == 135.9
    assert det["original_price"] == 169.99
    assert det["in_stock"] is True


def test_decathlon_collision_free_product_ids():
    id_a = DecathlonScraper.extract_canonical_product_id(
        "https://www.decathlon.it/p/mp/nike-vomero-plus/839b5ea3-b3c9-49d7-9654-79d0d8d6ad56/c4"
    )
    id_b = DecathlonScraper.extract_canonical_product_id(
        "https://www.decathlon.it/p/mp/bici-corsa-carbon/11112222-aaaa-bbbb-cccc-000000000001/c4"
    )
    id_c = DecathlonScraper.extract_canonical_product_id(
        "https://www.decathlon.it/p/scarpe-running-uomo-adidas-adizero-evo-sl/372979/m8968093"
    )
    id_legacy = DecathlonScraper.extract_canonical_product_id(
        "https://www.decathlon.it/p/scarpe-running/_/R-p-340562"
    )

    assert id_a == "839b5ea3-b3c9-49d7-9654-79d0d8d6ad56_c4"
    assert id_b == "11112222-aaaa-bbbb-cccc-000000000001_c4"
    assert id_a != id_b
    assert id_c == "372979_m8968093"
    assert id_legacy == "340562"


def test_shopify_country_it_and_per_variant_pricing_and_zero_compare():
    bb = BasketballStoreScraper()
    captured = []

    def _fake_fetch(url, params=None, retries=1):
        captured.append((url, params))
        if url.endswith(".js"):
            return {
                "id": 12345,
                "title": "Jordan Shoe",
                "vendor": "Jordan",
                "price": 8000,
                "compare_at_price": None,
                "options": [{"name": "Size", "position": 1}],
                "variants": [
                    # Winning cheapest available variant has NO discount (compare_at_price=None)
                    {"id": 1, "options": ["42"], "available": True, "price": 8000, "compare_at_price": None},
                    # Unrelated higher-priced variant has compare_at_price 18000 — must NOT fabricate 55% discount on 80 EUR!
                    {"id": 2, "options": ["43"], "available": True, "price": 15000, "compare_at_price": 18000},
                ],
                "images": ["//cdn.shopify.com/shoe.jpg"],
            }
        return {
            "resources": {
                "results": {
                    "products": [
                        {
                            "id": 12345,
                            "title": "Jordan Shoe",
                            "vendor": "Jordan",
                            "price": "80.00",
                            "compare_at_price_max": "0.00",
                            "url": "/products/jordan-shoe",
                            "image": "https://cdn.shopify.com/shoe.jpg",
                        }
                    ]
                }
            }
        }

    with patch.object(bb, "_fetch_json", side_effect=_fake_fetch):
        offers = bb.search("jordan", limit=3)

    assert len(offers) == 1
    assert offers[0].price == 80.0
    assert offers[0].original_price is None
    assert all((params or {}).get("country") == "IT" for _, params in captured)

    # Collection builder must also keep compare_at_price aligned with winning variant & ignore 0.00
    ip = IntersportScraper()
    built = ip._build_offer_from_collection_product(
        {
            "id": 999,
            "title": "Salomon Genesis",
            "vendor": "Salomon",
            "options": [{"name": "Taglia"}],
            "variants": [
                {"id": 10, "option1": "42", "available": True, "price": "75.00", "compare_at_price": "0.00"},
                {"id": 11, "option1": "43", "available": True, "price": "120.00", "compare_at_price": "150.00"},
            ],
            "images": [{"src": "https://cdn.shopify.com/gen.jpg"}],
        },
        "https://www.intersport.it/products/salomon-genesis",
    )
    assert built is not None
    assert built.price == 75.0
    assert built.original_price is None

    # DFSportScraper inherits ShopifyBaseScraper collection crawl
    df = DFSportScraper()
    assert hasattr(df, "fetch_collection_offers")


def test_alltricks_cross_sell_isolation_sentinel_and_category_redirect():
    at = AlltricksScraper()

    # 1. One-size watch with #form_current_product (no size select) + cross-sell .productCard select
    watch_html = """
    <html><body>
      <script type="application/ld+json">
        {
          "@type": "Product",
          "offers": {
            "@type": "AggregateOffer",
            "lowPrice": "249.00",
            "offers": [{"@type": "Offer", "price": "249.00", "availability": "https://schema.org/InStock"}]
          }
        }
      </script>
      <form id="form_current_product"><button type="submit">Aggiungi</button></form>
      <div class="productCard">
        <select name="product_id">
          <option value="1" data-label="34-38" data-stock-label="In stock">34-38</option>
          <option value="2" data-label="38-42" data-stock-label="In stock">38-42</option>
        </select>
      </div>
    </body></html>
    """
    with patch.object(at, "_fetch_html", return_value=watch_html):
        det = at.fetch_pdp_details("https://www.alltricks.it/F-11940-gps/P-2227576-garmin_forerunner")
    assert det["sizes"] == []
    assert det["price"] == 249.0
    assert det["in_stock"] is True

    # 2. Discontinued /C-... CollectionPage redirect must report in_stock=False
    cat_html = """
    <html><head>
      <link rel="canonical" href="https://www.alltricks.it/C-136645-garmin" />
      <script type="application/ld+json">{"@type":"CollectionPage","name":"Garmin"}</script>
    </head><body></body></html>
    """
    with patch.object(at, "_fetch_html", return_value=cat_html):
        det_dead = at.fetch_pdp_details("https://www.alltricks.it/F-11940-gps/P-1939051-discontinued")
    assert det_dead["in_stock"] is False
    assert _is_category_redirect(
        "https://www.alltricks.it/F-11940-gps/P-1939051-discontinued",
        "https://www.alltricks.it/C-136645-garmin",
    ) is True

    # 3. Constructor.io 99999 sentinel rejected & canonical P-<id> extracted
    search_payload = {
        "response": {
            "results": [
                {
                    "value": "OOS Sentinel Item",
                    "data": {"id": "9991", "url": "https://www.alltricks.it/F-1/P-1001-oos", "price": 99999.0},
                },
                {
                    "value": "Garmin Edge 1040",
                    "data": {
                        "id": "22346229999",
                        "url": "https://www.alltricks.it/F-11915-gps/P-2227576-edge_1040",
                        "brand": "Garmin",
                        "price": 499.0,
                        "sale_price": 399.0,
                        "image_url": "https://product-cdn.alltricks.com/large/1/5395370.jpg",
                    },
                },
            ]
        }
    }
    with patch.object(at, "_fetch_json", return_value=search_payload), patch.object(
        at, "fetch_pdp_details", return_value={"sizes": [], "gallery_images": [], "in_stock": True, "price": 399.0, "original_price": 499.0}
    ):
        offers = at.search("garmin", limit=5)
    assert len(offers) == 1
    assert offers[0].product_id == "2227576"
    assert offers[0].price == 399.0


def test_tradeinn_fullres_gallery_italy_only_price_and_sport_filter():
    tr = TradeinnScraper()
    gal = tr.build_gallery_urls("142274151", "https://www.tradeinn.com/runnerinn/it/hoka-clifton-10/142274151/p", image_created=4)
    assert gal == [
        "https://www.tradeinn.com/f/14227/142274151/hoka-clifton-10.webp",
        "https://www.tradeinn.com/f/14227/142274151_2/hoka-clifton-10.webp",
        "https://www.tradeinn.com/f/14227/142274151_3/hoka-clifton-10.webp",
        "https://www.tradeinn.com/f/14227/142274151_4/hoka-clifton-10.webp",
    ]
    assert not any("_1/" in u or "/h/" in u for u in gal)

    assert tr.is_non_sport_url("https://www.tradeinn.com/bricoinn/it/sacchetti-cani/12345/p") is True
    assert tr.is_non_sport_url("https://www.tradeinn.com/kidinn/it/giocattolo/12345/p") is True
    assert tr.is_non_sport_url("https://www.tradeinn.com/runnerinn/it/hoka-clifton/12345/p") is False

    # Search must skip non-sport shops AND items missing Italy (98:) price
    fake_resp = MagicMock(status_code=200, text="ok")
    fake_resp.json.return_value = {
        "results": [
            {
                "id": "140000001",
                "product": {
                    "title": "Dog Poop Bags",
                    "uri": "https://www.tradeinn.com/bricoinn/it/dog-bags/140000001/p",
                    "attributes": {"price_all_91_to_100": {"text": ["98:9.99"]}},
                },
            },
            {
                "id": "140000002",
                "product": {
                    "title": "Indonesia Only Shoe",
                    "uri": "https://www.tradeinn.com/runnerinn/it/shoe/140000002/p",
                    "attributes": {"price_all_111_to_120": {"text": ["112:12203238.49"]}},
                },
            },
        ]
    }
    with patch.object(tr.session, "post", return_value=fake_resp):
        assert tr.search("hoka", limit=5) == []


def test_deporvillage_fractional_sizes_and_pdp_pvp():
    # Fractional parenthesized EU sizes must NEVER collapse to integer
    assert normalize_sizes([
        "40(2/3) EU - 7 UK - 7.5 US",
        "42(2/3) EU - 8.5 UK - 9 US",
        "43(1/3) EU - 9 UK - 9.5 US",
        "46 (UK 11)",
    ]) == ["40.5", "42.5", "43.5", "46"]

    dv = DeporvillageScraper()
    pdp_html = """
    <html><body>
      <script type="application/ld+json">
        {"@type":"ProductGroup","hasVariant":[{"@type":"Product","size":"40(2/3) EU - 7 UK - 7.5 US","offers":{"@type":"Offer","price":"135.95","availability":"https://schema.org/InStock"}}]}
      </script>
      <del class="fQBeFa_amount">142,95 €</del>
      <del class="fQBeFa_amount">169,99 €</del>
    </body></html>
    """
    with patch.object(dv, "_fetch_html", return_value=pdp_html):
        det = dv.fetch_pdp_details("https://www.deporvillage.it/scarpe-test")
    assert det["sizes"] == ["40.5"]
    assert det["price"] == 135.95
    assert det["original_price"] == 169.99


def test_runningwarehouse_scoped_srp_real_gallery_and_brand():
    rw = RunningWarehouseScraper()
    pdp_html = """
    <html><body>
      <div class="desc_top-head-price">
        <span class="afterpay-price">129,90 €</span>
      </div>
      <img src="https://img.runningwarehouse.eu/watermark/rs.php?path=HCW10BW-BL-1.jpg&nw=455" />
      <img src="https://img.runningwarehouse.eu/watermark/rs.php?path=HCW10BW-BL-2.jpg&nw=455" />
      <section class="similar-products">Asics Novablast SRP 150,00 €</section>
    </body></html>
    """
    with patch.object(rw, "_fetch_html", return_value=pdp_html):
        det = rw.fetch_pdp_details("https://www.runningwarehouse.eu/Hoka/descpage-HCW10BW-IT.html")
    assert det["price"] == 129.9
    assert det["original_price"] is None  # Must NOT steal SRP 150,00 from Similar Products!
    assert det["gallery_images"] == [
        "https://img.runningwarehouse.eu/watermark/rs.php?path=HCW10BW-BL-1.jpg&nw=500",
        "https://img.runningwarehouse.eu/watermark/rs.php?path=HCW10BW-BL-2.jpg&nw=500",
    ]


def test_misterrunning_nencini_and_nike_pdp_fixes():
    # MisterRunning PDP price without JSON-LD + Offer original_price == price sanitization
    mr = MisterRunningScraper()
    mr_html = """
    <html><body>
      <span itemprop="price" content="137.50">€ 137,50</span>
      <span class="first_price">Prima era € 200,00</span>
      <div class="opt opt_on" data-eu="41.5">8</div>
      <div class="opt opt_on" data-eu="43.5">9.5</div>
    </body></html>
    """
    with patch.object(mr, "_fetch_html", return_value=mr_html):
        det = mr.fetch_pdp_details("https://www.misterrunning.com/it/asics-nimbus.html")
    assert det["price"] == 137.5
    assert det["original_price"] == 200.0
    assert det["sizes"] == ["41.5", "43.5"]

    o_eq = Offer(store_id="misterrunning", store_name="Mister Running", title="Test", price=100.0, original_price=100.0, url="https://example.com/1")
    assert o_eq.original_price is None

    # Nencini PDP live price + original_price + fishing junk rejected
    nc = NenciniSportScraper()
    nc_html = """
    <html><body>
      <span class="main-price">€ 101, 50</span>
      <span class="regular-price">€ 145,00</span>
    </body></html>
    """
    with patch.object(nc, "_ensure_session"), patch.object(nc, "_fetch_html", return_value=nc_html):
        ndet = nc.fetch_pdp_details("https://www.nencinisport.it/it/hoka-torrent.html")
    assert ndet["price"] == 101.5
    assert ndet["original_price"] == 145.0
    assert ProductNormalizer.is_non_sport_junk("Seika Ink Shot 8'6\" Canna da Pesca") is True

    # Nike Gift Card €0 rejected + contentImages gallery extracted skipping videos
    nk = NikeScraper()
    wall_html = """
    <html><body><script id="__NEXT_DATA__" type="application/json">
    {"props":{"pageProps":{"initialState":{"Wall":{"productGroupings":[{"products":[
      {"productCode":"GC-001","isGiftCard":true,"copy":{"title":"Carta regalo digitale Nike"},"prices":{"currentPrice":0},"pdpUrl":{"url":"/it/t/gift-card"}},
      {"productCode":"IM2541-700","copy":{"title":"Nike Pegasus Plus 2","subTitle":"Uomo"},"prices":{"currentPrice":169.99},"pdpUrl":{"url":"/it/t/pegasus-plus-2/IM2541-700"}}
    ]}]}}}}}
    </script></body></html>
    """
    wall_offers = nk._parse_wall_products(wall_html, limit=5, fetch_sizes=False)
    assert len(wall_offers) == 1
    assert wall_offers[0].product_id == "IM2541-700"

    nike_pdp = """
    <html><body><script id="__NEXT_DATA__" type="application/json">
    {"props":{"pageProps":{"selectedProduct":{
      "prices":{"currentPrice":169.99,"initialPrice":189.99},
      "contentImages":[
        {"cardType":"image","properties":{"squarish":{"url":"https://static.nike.com/a/1.png"}}},
        {"cardType":"video","properties":{"squarish":{"url":"https://static.nike.com/a/vid.png"}}},
        {"cardType":"image","properties":{"squarish":{"url":"https://static.nike.com/a/2.png"}}}
      ]
    }}}}
    </script></body></html>
    """
    with patch.object(nk, "_fetch_html", return_value=nike_pdp):
        nk_det = nk.fetch_pdp_details("https://www.nike.com/it/t/pegasus-plus-2/IM2541-700")
    assert nk_det["gallery_images"] == ["https://static.nike.com/a/1.png", "https://static.nike.com/a/2.png"]


def test_awin_pipe_split_productserve_and_footpatrol_uk_sizing():
    assert clean_image_url("https://a.jpg|https://b.jpg") is None

    imp = AwinFeedImporter(api_key="", publisher_id="")
    bstn_rows = [
        {
            "merchant_product_id": "BSTN-01",
            "product_name": "Nike Vomero 18 Running",
            "brand_name": "Nike",
            "search_price": "149.99",
            "currency": "EUR",
            "in_stock": "1",
            "merchant_deep_link": "https://www.bstn.com/eu_it/p/nike-vomero-18-01",
            "merchant_image_url": "https://www.bstn.com/media/1.jpg",
            "aw_image_url": "https://images2.productserve.com/?url=bstn",
            "additional_image_link": "https://www.bstn.com/media/2.jpg|https://www.bstn.com/media/3.jpg",
            "Fashion:size": "43",
        }
    ]
    items, _ = imp.parse_feed_rows(bstn_rows, store_id="bstn", store_name="BSTN", max_items=10)
    assert len(items) == 1
    gal = items[0]["offer"].gallery_images
    assert gal == [
        "https://www.bstn.com/media/1.jpg",
        "https://www.bstn.com/media/2.jpg",
        "https://www.bstn.com/media/3.jpg",
    ]
    assert not any("productserve.com" in u or "|" in u for u in gal)

    fp_row = {
        "merchant_product_id": "001337935",
        "product_name": "adidas Originals Samba OG",
        "brand_name": "Adidas",
        "search_price": "114.95",
        "currency": "EUR",
        "in_stock": "1",
        "merchant_deep_link": "https://www.footpatrol.it/products/1226592?variant=55129360564547",
        "merchant_image_url": "https://cdn.shopify.com/fp.jpg",
        "Fashion:size": "6.5",
    }
    assert _resolve_canonical_offer_product_id(fp_row, "footpatrol") == "1226592"
    fp_items, _ = imp.parse_feed_rows([fp_row], store_id="footpatrol", store_name="Footpatrol", max_items=10)
    assert len(fp_items) == 1
    assert fp_items[0]["offer"].product_id == "1226592"
    assert fp_items[0]["offer"].available_sizes == ["40"]  # UK 6.5 -> EU 40


def test_no_fake_reviews_or_contacts_and_accurate_store_metadata(tmp_path):
    # 1. SupabaseClient must never fabricate reviews or fake support@ / @store handles
    sb = SupabaseClient(base_url="https://example.supabase.co", api_key="test")
    with patch.object(sb, "get_store", return_value={"id": "footpatrol", "name": "Footpatrol", "rating": "4.1"}), patch.object(
        sb, "get_store_reviews", return_value=[]
    ), patch.object(sb, "_request", return_value={"status": 200, "data": [], "content_range": "0-0/0"}):
        details = sb.get_store_details("footpatrol")
    assert details["customer_reviews"] == []
    assert details["contact_email"] is None
    assert details["social_instagram"] is None

    # 2. SQLite fallback Database.get_store_details must also never return fake reviews/phones/emails
    local_db = Database(db_path=str(tmp_path / "test.db"))
    local_db.use_supabase = False
    local_details = local_db.get_store_details("bshopzone")
    assert local_details["customer_reviews"] == []
    assert local_details["contact_email"] is None
    assert local_details["contact_phone"] is None
    assert local_details["social_instagram"] is None

    # 3. Bshopzone metadata & Italian domains accurate
    assert "outdoor" in STORE_METADATA["bshopzone"]["description"].lower()
    assert "basket" not in STORE_METADATA["bshopzone"]["description"].lower()
    assert STORE_DOMAIN_TO_ID["nonsolosport.it"] == "nonsolosport"
    assert STORE_DOMAIN_TO_ID["bshopzone.it"] == "bshopzone"

    # 4. SupabaseClient.upsert_offers_batch rejects sentinel prices & malformed list product_ids
    bad_sentinel = Offer(store_id="alltricks", store_name="Alltricks", product_id="1", title="Garmin Watch", price=99999.0, url="https://alltricks.it/p/1")
    bad_list_pid = Offer(store_id="top4running", store_name="Top4Running", product_id="['1']", title="Nike Shoe", price=100.0, url="https://top4running.it/p/1")
    saved = sb.upsert_offers_batch([
        {"cluster_key": "k1", "canonical_name": "Garmin Watch", "brand": "Garmin", "category": "gps_watch", "gender": "Unisex", "offer": bad_sentinel},
        {"cluster_key": "k2", "canonical_name": "Nike Shoe", "brand": "Nike", "category": "running_shoes", "gender": "Unisex", "offer": bad_list_pid},
    ])
    assert saved == 0
