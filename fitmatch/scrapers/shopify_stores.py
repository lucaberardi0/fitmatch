from fitmatch.scrapers.shopify_base import ShopifyBaseScraper


class SportITScraper(ShopifyBaseScraper):
    """Scraper for SportIT (sportit.com) — Italian multisport leader (Calcio, Padel, Tennis, Running, Nuoto, Sci)."""

    store_id = "sportit"
    store_name = "SportIT"
    base_url = "https://www.sportit.com"
    rating = 4.8
    review_count = 13900
    formatted_review_count = "13,9K"
    card_theme = "white"
    accent_color = "#0055A4"
    free_shipping_threshold = 59.90
    standard_shipping_cost = 5.99
    courier = "GLS / DHL / InPost"


class TennisPointScraper(ShopifyBaseScraper):
    """Scraper for Tennis-Point Italia (tennis-point.it) — #1 European specialist for Tennis & Padel."""

    store_id = "tennis_point"
    store_name = "Tennis-Point"
    base_url = "https://www.tennis-point.it"
    rating = 4.1
    review_count = 9200
    formatted_review_count = "9,2K"
    card_theme = "white"
    accent_color = "#E30613"
    free_shipping_threshold = 59.0
    standard_shipping_cost = 5.99
    courier = "DHL / UPS"


class BasketballStoreScraper(ShopifyBaseScraper):
    """Scraper for Basketball Store (basketballstore.net) — #1 Italian specialist for Basketball & NBA gear."""

    store_id = "basketballstore"
    store_name = "Basketball Store"
    base_url = "https://www.basketballstore.net"
    rating = 4.9
    review_count = 474
    formatted_review_count = "474"
    card_theme = "dark"
    accent_color = "#FF6B00"
    free_shipping_threshold = 50.0
    standard_shipping_cost = 6.90
    courier = "BRT / UPS / Poste"


class NonSoloSportScraper(ShopifyBaseScraper):
    """Scraper for NonSoloSport (nonsolosport.it) — Italian omnichannel multisport & footwear retailer."""

    store_id = "nonsolosport"
    store_name = "NonSoloSport"
    base_url = "https://www.nonsolosport.it"
    rating = 4.5
    review_count = 5300
    formatted_review_count = "5,3K"
    card_theme = "white"
    accent_color = "#1D1D1B"
    free_shipping_threshold = 89.99
    standard_shipping_cost = 5.00
    courier = "BRT"


class IntersportScraper(ShopifyBaseScraper):
    """Scraper for Intersport Italia (intersport.it) — International multisport group across Running, Calcio, Sci, Basket, Ciclismo."""

    store_id = "intersport"
    store_name = "Intersport Italia"
    base_url = "https://www.intersport.it"
    rating = 4.3
    review_count = 1200
    formatted_review_count = "1,2K"
    card_theme = "white"
    accent_color = "#E2001A"
    free_shipping_threshold = 59.0
    standard_shipping_cost = 5.90
    courier = "GLS / BRT"


class BshopzoneScraper(ShopifyBaseScraper):
    """Scraper for Bshopzone (bshopzone.it) — Italian Outdoor, Climbing, Trail Running & Ski-Mountaineering specialist."""

    store_id = "bshopzone"
    store_name = "Bshopzone"
    base_url = "https://www.bshopzone.it"
    rating = 4.5
    review_count = 390
    formatted_review_count = "390"
    card_theme = "white"
    accent_color = "#2E7D32"
    free_shipping_threshold = 100.0
    standard_shipping_cost = 10.00
    courier = "BRT / SDA / GLS"


class All4CyclingScraper(ShopifyBaseScraper):
    """Scraper for All4cycling (all4cycling.com) — Italian Cycling, Triathlon, GPS Watches & HRM specialist."""

    store_id = "all4cycling"
    store_name = "All4cycling"
    base_url = "https://www.all4cycling.com"
    rating = 4.6
    review_count = 12500
    formatted_review_count = "12,5K"
    card_theme = "white"
    accent_color = "#E30613"
    free_shipping_threshold = 79.0
    standard_shipping_cost = 6.50
    courier = "GLS / BRT / InPost"


class EvolutionBikesScraper(ShopifyBaseScraper):
    """Scraper for Evolution Bikes (evolutionbikes.it) — Italian Cycling, GPS Computers, Sportwatches & Sensors retailer."""

    store_id = "evolutionbikes"
    store_name = "Evolution Bikes"
    base_url = "https://www.evolutionbikes.it"
    rating = 3.9
    review_count = 3000
    formatted_review_count = "3,0K"
    card_theme = "white"
    accent_color = "#1B75BC"
    free_shipping_threshold = 99.0
    standard_shipping_cost = 6.90
    courier = "GLS / BRT"


class AthleticScraper(ShopifyBaseScraper):
    """Scraper for Athletic Milano (athletic.it) — Historic Milanese technical running specialist."""

    store_id = "athletic"
    store_name = "Athletic Milano"
    base_url = "https://www.athletic.it"
    rating = 4.8
    review_count = 850
    formatted_review_count = "850"
    card_theme = "white"
    accent_color = "#1D4ED8"
    free_shipping_threshold = 60.0
    standard_shipping_cost = 5.80
    courier = "Corriere Espresso"
    country = "IT"
    logo_url = "https://goopfdvnqhdmsoutkldp.supabase.co/storage/v1/object/public/store-logos/athletic.png"


class AnimaSportivaScraper(ShopifyBaseScraper):
    """Scraper for Anima Sportiva (animasportiva.com) — Italian multisport leader across Running, Nuoto, Trekking, Calcio & Padel."""

    store_id = "animasportiva"
    store_name = "Anima Sportiva"
    base_url = "https://www.animasportiva.com"
    rating = 4.9
    review_count = 12000
    formatted_review_count = "12K"
    card_theme = "white"
    accent_color = "#0055A4"
    free_shipping_threshold = 80.0
    standard_shipping_cost = 7.90
    courier = "Corriere Espresso"
    country = "IT"
    logo_url = "https://goopfdvnqhdmsoutkldp.supabase.co/storage/v1/object/public/store-logos/animasportiva.png"


class PennenteOutdoorScraper(ShopifyBaseScraper):
    """Scraper for Pennente Outdoor (pennenteoutdoor.it) — Italian Outdoor, Climbing, Trail Running & Ski specialist."""

    store_id = "pennenteoutdoor"
    store_name = "Pennente Outdoor"
    base_url = "https://www.pennenteoutdoor.it"
    rating = 4.7
    review_count = 620
    formatted_review_count = "620"
    card_theme = "white"
    accent_color = "#1B5E20"
    free_shipping_threshold = 100.0
    standard_shipping_cost = 5.00
    courier = "Corriere Espresso"
    country = "IT"
    logo_url = "https://goopfdvnqhdmsoutkldp.supabase.co/storage/v1/object/public/store-logos/pennenteoutdoor.png"


class Space23Scraper(ShopifyBaseScraper):
    """Scraper for Space23 (space23.it) — Italian Basketball, Jordan, Running & Athletic Footwear specialist."""

    store_id = "space23"
    store_name = "Space23"
    base_url = "https://www.space23.it"
    rating = 4.7
    review_count = 5400
    formatted_review_count = "5,4K"
    card_theme = "dark"
    accent_color = "#111111"
    free_shipping_threshold = 60.0
    standard_shipping_cost = 5.80
    courier = "BRT"
    country = "IT"
    logo_url = "https://goopfdvnqhdmsoutkldp.supabase.co/storage/v1/object/public/store-logos/space23.png"


class ProMStoreScraper(ShopifyBaseScraper):
    """Scraper for Pro-M Store (pro-mstore.com) — Italian Cycling, MTB, Road, Oakley, Fox, Shimano & Garmin megastore."""

    store_id = "promstore"
    store_name = "Pro-M Store"
    base_url = "https://www.pro-mstore.com"
    rating = 4.6
    review_count = 1500
    formatted_review_count = "1,5K"
    card_theme = "dark"
    accent_color = "#D32F2F"
    free_shipping_threshold = 49.0
    standard_shipping_cost = 4.90
    courier = "BRT / DHL"
    country = "IT"
    logo_url = "https://goopfdvnqhdmsoutkldp.supabase.co/storage/v1/object/public/store-logos/promstore.png"


class PadelPROShopScraper(ShopifyBaseScraper):
    """Scraper for PadelPROShop (padelproshop.com/it) — #1 European Padel specialist with native Italian storefront."""

    store_id = "padelproshop"
    store_name = "PadelPROShop"
    base_url = "https://padelproshop.com/it"
    rating = 4.6
    review_count = 8500
    formatted_review_count = "8,5K"
    card_theme = "white"
    accent_color = "#00875A"
    free_shipping_threshold = 100.0
    standard_shipping_cost = 3.99
    courier = "UPS Standard"
    country = "EU"
    logo_url = "https://goopfdvnqhdmsoutkldp.supabase.co/storage/v1/object/public/store-logos/padelproshop.png"
