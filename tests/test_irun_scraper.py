from unittest.mock import MagicMock

from fitmatch.crawler import CategoryCrawler
from fitmatch.scrapers.irun import IRunScraper


SAMPLE_LISTING_HTML = """
<html><body>
  <article class="c-productCard c-productCard--shoe js-productCard" id="maindiv140530-01">
    <a class="c-productCard__content" data-brand="Polar" data-category="Elettronica/Orologi/Polar"
       data-name="Grit X2 Pro" data-price="559.00"
       href="/elettronica/orologi/polar/Grit-X2-Pro_fiche_140530.html" id="produit_140530-01">
      <div class="c-productCard__header">
        <picture>
          <source srcset="https://photo.i-run.fr/polar-grit-x2-pro-electronique-817374-1-gm.jpg 1x, https://photo.i-run.fr/polar-grit-x2-pro-electronique-817374-1-g.jpg 2x"/>
          <img class="c-productCard__header__img" src="https://photo.i-run.fr/polar-grit-x2-pro-electronique-817374-1-gm.jpg" />
        </picture>
      </div>
      <span class="c-productCard__price">
        <span aria-hidden="true" class="c-productCard__suggestedPrice">749&nbsp;€</span>
        <span aria-hidden="true" class="c-productCard__currentPrice">559&nbsp;€</span>
      </span>
    </a>
  </article>
  <article class="c-productCard c-productCard--shoe js-productCard" id="maindiv140530-02">
    <a class="c-productCard__content" data-brand="Polar" data-name="Grit X2 Pro" data-price="559.00"
       href="/elettronica/orologi/polar/Grit-X2-Pro_fiche_140530.html?v=02" id="produit_140530-02">
      <img class="c-productCard__header__img" src="https://static.i-run.fr/753/site_v2/img/loading.gif" />
    </a>
  </article>
  <article class="c-productCard c-productCard--shoe js-productCard" id="maindiv146077-01">
    <a class="c-productCard__content" data-brand="COROS" data-name="Pace 4" data-price="269.00"
       href="/elettronica/orologi/coros/Pace-4_fiche_146077.html" id="produit_146077-01">
      <img class="c-productCard__header__img" src="https://photo.i-run.fr/coros-pace-4-888-1-g.jpg" />
    </a>
  </article>
</body></html>
"""

SAMPLE_PDP_HTML = """
<html><head>
<script type="application/ld+json">
[
  {
    "@context": "https://schema.org/",
    "@type": "ProductGroup",
    "name": "Polar Grit X2 Pro",
    "url": "https://www.i-run.it/elettronica/orologi/polar/Grit-X2-Pro_fiche_140530.html",
    "productGroupID": "140530",
    "hasVariant": [
      {
        "@type": "Product",
        "sku": "140530-01",
        "size": "TU",
        "offers": {
          "@type": "Offer",
          "price": "559.00",
          "availability": "https://schema.org/InStock"
        }
      },
      {
        "@type": "Product",
        "sku": "140530-02",
        "size": "S",
        "offers": {
          "@type": "Offer",
          "price": "559.00",
          "availability": "https://schema.org/OutOfStock"
        }
      }
    ]
  }
]
</script>
</head>
<body>
  <span class="c-productCard__suggestedPrice">749 €</span>
  <img src="https://static.i-run.fr/753/site_v2/img/loading.gif" />
  <img src="https://photo.i-run.fr/polar-grit-x2-pro-electronique-817374-1-z.jpg" />
  <img data-src="https://photo.i-run.fr/polar-grit-x2-pro-electronique-817374-2-z.jpg" />
</body></html>
"""


def test_irun_parse_listing_cards_dedupes_variants_and_skips_loading_gif():
    scraper = IRunScraper()
    offers = scraper.parse_listing_cards(SAMPLE_LISTING_HTML, limit=20)
    assert len(offers) == 2

    polar = offers[0]
    assert polar.store_id == "irun"
    assert polar.product_id == "140530"
    assert polar.brand == "Polar"
    assert polar.title == "Polar Grit X2 Pro"
    assert polar.price == 559.0
    assert polar.original_price == 749.0
    assert polar.url == "https://www.i-run.it/elettronica/orologi/polar/Grit-X2-Pro_fiche_140530.html"
    assert polar.image_url == "https://photo.i-run.fr/polar-grit-x2-pro-electronique-817374-1-g.jpg"

    coros = offers[1]
    assert coros.brand == "Coros"
    assert coros.price == 269.0
    assert coros.original_price is None


def test_irun_fetch_pdp_details_extracts_jsonld_sizes_and_gallery():
    scraper = IRunScraper()
    scraper._fetch_html = lambda url: SAMPLE_PDP_HTML
    pdp = scraper.fetch_pdp_details("https://www.i-run.it/elettronica/orologi/polar/Grit-X2-Pro_fiche_140530.html")
    assert pdp["in_stock"] is True
    assert pdp["price"] == 559.0
    assert pdp["original_price"] == 749.0
    assert pdp["sizes"] == ["Unica"]
    assert all("loading.gif" not in u for u in pdp["gallery_images"])
    assert len(pdp["gallery_images"]) == 2


def test_crawler_crawl_irun_indexes_mocked_catalog():
    mock_db = MagicMock()
    mock_db.upsert_offers_batch.return_value = 2
    crawler = CategoryCrawler(db=mock_db, fast_mode=True)

    calls = []

    def fake_fetch(url, params=None):
        calls.append(url)
        if url == "https://www.i-run.it/elettronica/orologi/":
            return SAMPLE_LISTING_HTML
        return "<html><body></body></html>"

    crawler.irun._fetch_html = fake_fetch
    count = crawler.crawl_irun(max_items=20)
    assert count == 2
    assert mock_db.upsert_offers_batch.called
    mock_db.record_crawl_log.assert_called_once()
