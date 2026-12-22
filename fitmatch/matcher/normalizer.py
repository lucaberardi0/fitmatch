import re
from typing import List, Dict, Optional, Tuple
from collections import defaultdict
from fitmatch.models import Offer, MatchedProductGroup

KNOWN_BRANDS = [
    # Top Running & Athletic Brands
    "nike", "adidas", "asics", "brooks", "hoka", "on running", "on", "saucony",
    "puma", "new balance", "mizuno", "under armour", "salomon", "altra", "la sportiva",
    "scarpa", "dynafit", "inov-8", "inov8", "topo athletic", "joma", "newton", "craft", "diadora",
    "nnormal", "norda", "reebok", "veja", "scott", "merrell", "361", "karhu", "ronhill", "mount to coast", "aku",
    "new era", "barts", "bauerfeind", "mitchell & ness",

    # Technical Running & Outdoor Apparel Brands
    "odlo", "saysky", "maloja", "alé", "x-bionic", "xbionic", "uyn", "2xu",
    "gorewear", "cmp", "karpos", "montura", "ciele", "42k running", "42k", "otso",
    "oxsitis", "raidlight", "bv sport", "sidas", "soar", "satisfy", "tracksmith",
    "regatta", "helly hansen", "haglöfs", "haglofs", "rab", "salewa", "mammut",
    "millet", "the north face", "north face", "patagonia", "columbia", "arc'teryx", "arcteryx",
    "black diamond", "petzl", "leki", "camelbak", "osprey", "deuter", "buff", "compressport",
    "assos", "cep", "mico",

    # Electronics & Optics
    "garmin", "polar", "suunto", "coros", "amazfit", "wahoo", "bryton", "igpsport", "oakley", "bliz",
    "rudy project", "100%", "shokz", "aftershokz", "huawei", "xiaomi", "samsung", "haylou", "motorola", "casio", "nixon", "komono",
    "magene", "coospo", "hammerhead", "cycplus", "4iiii", "stryd", "whoop", "withings", "silva", "ledlenser", "sigma", "myzone",

    # Cycling & Helmets
    "shimano", "poc", "kask", "abus", "castelli", "sportful", "santini", "giro", "gobik", "dotout", "northwave", "rh+",
    "endura", "alé", "fox", "fox racing", "sidi", "gaerne", "fizik", "selle italia", "sram", "campagnolo", "met",
    "tacx", "favero", "assioma", "elite", "chris king", "brooks england", "continental", "vittoria", "michelin", "schwalbe",
    "specialized", "trek", "cannondale", "orbea", "bianchi", "giant", "cube", "merida", "canyon",

    # Padel & Tennis
    "bullpadel", "babolat", "head", "wilson", "nox", "starvie", "siux", "dunlop", "kuikma", "enebe", "drop shot", "black crown",
    "yonex", "tecnifibre", "prince", "prokennex", "k-swiss", "lotto", "ellesse", "fila", "champion", "rollerblade", "instinct trail",

    # Basketball & Team Sports
    "jordan", "air jordan", "spalding", "molten", "anta", "way of wade", "li-ning", "peak", "and1",
    "errea", "macron", "kappa", "givova", "umbro", "reusch", "uhlsport", "mikasa", "dc shoes", "polar skate co",

    # Winter Sports & Ski / Snow
    "atomic", "rossignol", "nordica", "fischer", "volkl", "völkl", "tecnica", "lange", "dalbello",
    "smith", "uvex", "sweet protection", "burton", "k2", "ortovox", "black crows", "blizzard",
    "dynastar", "elan", "colmar", "spyder",

    # Swim & Triathlon
    "arena", "speedo", "tyr", "jaked", "finis", "zoggs", "cressi", "aqua sphere", "zone3",

    # Recovery, Fitness & Nutrition
    "therabody", "theragun", "hyperice", "compex", "reboots", "enervit", "isostar", "sis", "maurten",
    "named sport", "namedsport", "powerbar", "ethic sport", "226ers", "leone 1947", "näak", "naak",

    # Outdoor, Climbing, Cycling & Padel Specialists
    "nox", "siux", "bullpadel", "black diamond", "petzl", "ferrino", "e9", "icebreaker",
    "poc", "specialized", "bmc", "crazy idea", "grivel", "edelrid", "kask", "fizik",
    "sidi", "assos", "santini", "giro", "bell", "endura", "troy lee designs",

    # Decathlon Brands
    "decathlon", "kiprun", "kipsta", "evadict", "kalenji", "quechua", "forclaz", "btwin",
    "van rysel", "rockrider", "triban", "domyos", "artengo"
]

STORE_NAMES_LOWER = {
    "mister running", "misterrunning", "alltricks", "top4running", "maxi sport",
    "maxisport", "cisalfa", "cisalfa sport", "running warehouse", "runningwarehouse",
    "deporvillage", "sportler", "nencini", "nencini sport", "df sport specialist",
    "tradeinn", "decathlon", "sportit", "tennis-point", "tennis point",
    "basketball store", "basketballstore", "nonsolosport", "intersport", "intersport italia",
    "bshopzone", "all4cycling", "evolution bikes", "evolutionbikes", "i-run", "irun",
    "mister tennis", "mistertennis", "oliunid", "oliunìd", "athletic", "athletic milano",
    "anima sportiva", "animasportiva", "pennente outdoor", "pennenteoutdoor",
    "space23", "space 23", "pro-m store", "promstore", "pro-mstore",
    "padelproshop", "padel pro shop", "shokz it", "generic", "none"
}

BRAND_ALIASES = {
    "on running": "On",
    "on-running": "On",
    "adidas originals": "Adidas",
    "adidas performance": "Adidas",
    "adidas sportswear": "Adidas",
    "adidas consortium": "Adidas",
    "adidas terrex": "Adidas",
    "asics": "Asics",
    "asics sportstyle": "Asics",
    "asics tiger": "Asics",
    "asics padel": "Asics",
    "nike jordan": "Jordan",
    "lasportiva": "La Sportiva",
    "black diamond": "Black Diamond",
    "crazy idea": "Crazy Idea",
    "hoka": "Hoka",
    "hoka one one": "Hoka",
    "nike running footwear": "Nike",
    "nike sportswear": "Nike",
    "nike sb": "Nike",
    "nike acg": "Nike",
    "mm6 maison margiela": "Maison Margiela",
    "maison margiela mm6": "Maison Margiela",
    "maison margiela": "Maison Margiela",
    "carhartt wip": "Carhartt WIP",
    "new era": "New Era",
    "moon boot": "Moon Boot",
    "levi's": "Levi's",
    "mammut": "Mammut",
    "ami paris": "AMI Paris",
    "roa": "ROA",
    "twojeys": "TwoJeys",
    "human made": "Human Made",
    "icecream": "ICECREAM",
    "thisisneverthat": "thisisneverthat",
    "air jordan": "Jordan",
    "völkl": "Völkl",
    "volkl": "Völkl",
    "li-ning": "Li-Ning",
    "k-swiss": "K-Swiss",
    "theragun": "Therabody",
    "north face": "The North Face",
    "the-north-face": "The North Face",
    "the north face": "The North Face",
    "under": "Under Armour",
    "under-armour": "Under Armour",
    "under armour": "Under Armour",
    "new-balance": "New Balance",
    "new balance": "New Balance",
    "la-sportiva": "La Sportiva",
    "la sportiva": "La Sportiva",
    "black-diamond": "Black Diamond",
    "black diamond": "Black Diamond",
    "tommy-hilfiger": "Tommy Hilfiger",
    "tommy hilfiger": "Tommy Hilfiger",
    "calvin-klein": "Calvin Klein",
    "calvin-klein-jeans": "Calvin Klein",
    "calvin-klein-underwear": "Calvin Klein",
    "calvin klein": "Calvin Klein",
    "helly-hansen": "Helly Hansen",
    "helly hansen": "Helly Hansen",
    "topo-athletic": "Topo Athletic",
    "topo athletic": "Topo Athletic",
    "ralph-lauren": "Ralph Lauren",
    "polo-ralph-lauren": "Ralph Lauren",
    "ralph lauren": "Ralph Lauren",
    "jack-%26-jones": "Jack & Jones",
    "jack-jones": "Jack & Jones",
    "jack-and-jones": "Jack & Jones",
    "le-coq-sportif": "Le Coq Sportif",
    "new-era": "New Era",
    "k-way": "K-Way",
    "x-socks": "X-Socks",
    "muc-off": "Muc-Off",
    "rock-experience": "Rock Experience",
    "north-sails": "North Sails",
    "pro-touch": "Pro Touch",
    "red-bull": "Red Bull",
    "best-company": "Best Company",
    "think-pink": "Think Pink",
    "levi-s": "Levi's",
    "o-neill": "O'Neill",
    "arc-teryx": "Arc'teryx",
    "arcteryx": "Arc'teryx",
    "kiprun": "Kiprun",
    "kalenji": "Kalenji",
    "xbionic": "X-Bionic",
    "x-bionic": "X-Bionic",
    "42k running": "42K Running",
    "42k": "42K Running",
    "2xu": "2XU",
    "uyn": "UYN",
    "cmp": "CMP",
    "alé": "Alé",
    "igpsport": "iGPSPORT",
    "inov8": "Inov-8",
    "inov-8": "Inov-8",
    "namedsport": "NamedSport",
    "named-sport": "NamedSport",
    "named sport": "NamedSport",
    "226ers": "226ERS",
    "naak": "Näak",
    "näak": "Näak",
    "cep": "CEP",
    "zone3": "Zone3",
    "mount to coast": "Mount To Coast",
    "100percent": "100%",
    "40weft": "40Weft",
    "40 weft": "40Weft",
    "4f": "4F",
    "3m": "3M",
    "wd-40": "WD-40",
    "brooks-england": "Brooks England",
    "brooks england": "Brooks England",
    "polar-skate-co": "Polar Skate Co.",
    "polar skate co": "Polar Skate Co.",
    "dc-shoes": "DC Shoes",
    "dc shoes": "DC Shoes",
    "instinct-trail": "Instinct Trail",
    "instinct trail": "Instinct Trail",
    "fox-racing": "Fox",
    "fox racing": "Fox",
    "fox-head": "Fox",
    "rh+": "RH+",
    "rh": "RH+",
    "drop-shot": "Drop Shot",
    "drop shot": "Drop Shot",
    "black-crown": "Black Crown",
    "black crown": "Black Crown",
    "shokz it": "Shokz",
    "aftershokz": "Shokz",
    "4iiii": "4iiii",
    "coospo": "Coospo",
    "magene": "Magene",
    "hammerhead": "Hammerhead",
    "cycplus": "Cycplus",
    "stryd": "Stryd",
    "whoop": "Whoop",
    "withings": "Withings",
    "reboots": "Reboots",
    "silva": "Silva",
    "ledlenser": "Ledlenser",
    "myzone": "Myzone",
}

NON_SPORT_JUNK_PATTERNS = [
    r"\bfurygan\b", r"\brevit\b", r"\brev'?it\b",
    r"\b(?:dainese|alpinestars)\b.*\b(?:moto(?:cicl\w*|\s*cross)?|knee\s*slider|denim|jeans|pelle|leather|tex\s*pants|drake\s*2)\b",
    r"\bd3o\s*ghost\b", r"\bmoto(?:cicl\w*|\s*cross)?\b.*\b(?:protezion[ei]|gomitier[ae]|ginocchier[ae]|paraschiena|casco|pantaloni)\b",
    r"\b(?:gomitier[ae]|ginocchier[ae]|paraschiena)\b.*\bmoto(?:cicl\w*|\s*cross)?\b",
    r"\bpantaloni\s+moto\b", r"\bcasco\s+moto\b",
    r"\bvetus\b", r"\bscambiatore\s+calore\b", r"\bmanicotto\s+dalla\s+testata\b",
    r"\bpacchetto\s+(?:gps\s+)?marino\b", r"\bmarine\b.*\b(?:vhf|ecoscandaglio|gps)\b",
    r"\bgarlando\b", r"\bcalciobalilla\b", r"\bbiliardino\b", r"\bparrucca\b", r"\batosa\b",
    r"\bdrake\s*2\s*tex\s*pants\b", r"\bkenny\s+(?:casco\s+moto|mascherina)\b",
    r"\bbarbie\b", r"\bbambol[ae]\b", r"\bposter\b", r"\baction\s+figure\b", r"\bfunko\b",
    r"\biphone\s*\d+\b", r"\bbirkenstock\b",
    r"\btrixie\b", r"\bpettorina\s+cani\b", r"\bcuccia\b", r"\bguinzagli[oi]\b",
    r"\bcroccantin[oi]\b", r"\bdogu00b4ou00b4rado\b",
    r"\bvictorinox\b", r"\bfiaschetta\s+trekking\s+inossidabile\b",
    r"\binvertika\b",
    # Fishing, hunting, garden tools, household/pet & gift-card non-sport noise
    r"\bseika\b", r"\bcann[ae]\s+da\s+pesca\b", r"\bmulinell[oi]\b", r"\bgreys\s+grepace\b", r"\b(?:fishing|fly)\s+reel\b", r"\bpace\s+3[/\s]4\s+reel\b",
    r"\bpala\s+terra\b", r"\bsenza\s+manico\b",
    r"\b(?:racchett[ae]\s+test|test\s+padel|pala\s+test|demo\s+racket)\b",
    r"\bgirell[ae]\s+(?:da\s+pesca|moschettone)\b", r"\bpesca\s+sportiva\b",
    r"\besc[ae]\s+artificial[ei]\b", r"\bami\s+da\s+pesca\b", r"\bsurfcasting\b",
    r"\bsacchetti\s+igienici\b", r"\blampad[ae]\s+alogen[ae]\b", r"\blampadin[ae]\b",
    r"\belmetto\s+militare\b", r"\bcarta\s+regalo\b", r"\bgift\s*card\b", r"\bbuono\s+regalo\b",
]

ICONIC_MODEL_BRANDS = {
    # Adidas
    "supernova": "Adidas", "adizero": "Adidas", "adistar": "Adidas", "adios": "Adidas", "boston": "Adidas",
    "takumi": "Adidas", "terrex": "Adidas", "ultraboost": "Adidas", "sl20": "Adidas", "dropset": "Adidas",
    "hyperboost": "Adidas", "evo sl": "Adidas", "adi365": "Adidas", "clima365": "Adidas", "own the run": "Adidas",
    # Nike
    "pegasus": "Nike", "vomero": "Nike", "zoom fly": "Nike", "rival fly": "Nike", "winflo": "Nike",
    "alphafly": "Nike", "vaporfly": "Nike",
    "invincible": "Nike", "streakfly": "Nike", "infinity": "Nike", "wildhorse": "Nike",
    "zegama": "Nike", "metcon": "Nike", "acg": "Nike", "nikecourt": "Nike", "nikelab": "Nike",
    "nikeskims": "Nike", "dri-fit": "Nike", "therma-fit": "Nike", "aeroswift": "Nike",
    "tech fleece": "Nike", "terra kiger": "Nike",
    # Reebok
    "nano": "Reebok", "nanoflex": "Reebok",
    # Under Armour
    "tribase": "Under Armour",
    # Puma
    "deviate nitro": "Puma", "velocity nitro": "Puma", "magnify nitro": "Puma", "magmax": "Puma", "foreverrun": "Puma", "fast-r": "Puma",
    # Asics
    "nimbus": "Asics", "cumulus": "Asics", "kayano": "Asics", "novablast": "Asics",
    "superblast": "Asics", "metaspeed": "Asics", "magic speed": "Asics", "trabuco": "Asics",
    "gt-2000": "Asics", "gt-1000": "Asics", "fujitrail": "Asics", "excite": "Asics", "gel-excite": "Asics",
    # Brooks
    "ghost": "Brooks", "glycerin": "Brooks", "adrenaline": "Brooks", "hyperion": "Brooks",
    "cascadia": "Brooks", "launch": "Brooks", "catamount": "Brooks", "caldera": "Brooks",
    # Hoka
    "clifton": "Hoka", "bondi": "Hoka", "speedgoat": "Hoka", "mach": "Hoka",
    "arahi": "Hoka", "challenger": "Hoka", "cielo": "Hoka", "rocket x": "Hoka", "mafate": "Hoka",
    # Saucony
    "endorphin": "Saucony", "triumph": "Saucony", "ride": "Saucony", "guide": "Saucony",
    "kinvara": "Saucony", "peregrine": "Saucony", "tempus": "Saucony",
    # Mizuno
    "wave rider": "Mizuno", "wave inspire": "Mizuno", "wave rebellion": "Mizuno", "wave sky": "Mizuno",
    "warmalite": "Mizuno",
    # On
    "cloudmonster": "On", "cloudsurfer": "On", "cloudrunner": "On", "cloudflow": "On",
    "cloudboom": "On", "cloudstratus": "On", "cloudtilt": "On", "cloudeclipse": "On",
    # New Balance
    "fuelcell": "New Balance", "fresh foam": "New Balance", "hierro": "New Balance",
    "sc elite": "New Balance", "supercomp": "New Balance",
    # Garmin
    "forerunner": "Garmin", "fenix": "Garmin", "epix": "Garmin", "instinct": "Garmin",
    "venu": "Garmin", "vivoactive": "Garmin", "edge": "Garmin", "enduro": "Garmin",
    "hrm 200": "Garmin", "hrm 600": "Garmin", "hrm-pro": "Garmin", "hrm-pro plus": "Garmin",
    "hrm-dual": "Garmin", "hrm dual": "Garmin", "hrm-fit": "Garmin", "hrm fit": "Garmin",
    "hrm-swim": "Garmin", "hrm swim": "Garmin", "running dynamics pod": "Garmin", "varia": "Garmin",
    # Polar
    "vantage": "Polar", "grit x": "Polar", "pacer": "Polar", "ignite": "Polar",
    "verity sense": "Polar", "polar h10": "Polar", "polar h9": "Polar",
    # Coros & Suunto
    "pace 3": "Coros", "pace 4": "Coros", "pace pro": "Coros", "apex 2": "Coros", "apex 4": "Coros", "vertix": "Coros",
    "coros pod": "Coros", "coros dura": "Coros", "coros beat": "Coros",
    "suunto race": "Suunto", "suunto vertical": "Suunto", "suunto run": "Suunto",
    "suunto wing": "Suunto", "suunto sonic": "Suunto", "suunto ocean": "Suunto", "suunto core": "Suunto",
    # Shokz & Recovery
    "openrun": "Shokz", "openswim": "Shokz", "openfit": "Shokz", "opendots": "Shokz", "openmove": "Shokz", "opencomm": "Shokz",
    "compex": "Compex",
    # Salomon
    "speedcross": "Salomon", "sense ride": "Salomon", "pulsar": "Salomon", "xa pro": "Salomon",
    "active skin": "Salomon", "adv skin": "Salomon", "s/lab": "Salomon", "s-lab": "Salomon",
    "bonatti": "Salomon", "sense aero": "Salomon", "cross run": "Salomon",
    # Odlo
    "zeroweight": "Odlo", "active warm": "Odlo",
    # Oakley
    "sutro": "Oakley", "radar": "Oakley", "jawbreaker": "Oakley", "encoder": "Oakley",
    # Bullpadel & Tennis
    "hack": "Bullpadel", "vertex": "Bullpadel", "indiga": "Bullpadel",
    "pure drive": "Babolat", "pure aero": "Babolat", "pure strike": "Babolat",
    "pro staff": "Wilson", "ezone": "Yonex", "vcore": "Yonex", "percept": "Yonex",
    # Basketball
    "lebron": "Nike", "giannis": "Nike", "sabrina": "Nike", "luka": "Jordan", "tatum": "Jordan",
    "harden": "Adidas", "curry": "Under Armour", "way of wade": "Li-Ning",
    # Winter Sports
    "hawx": "Atomic", "redster": "Atomic", "speedmachine": "Nordica", "promachine": "Nordica",
    # Wahoo / Tacx
    "kickr": "Wahoo", "elemnt": "Wahoo", "flux": "Tacx", "neo": "Tacx"
}

ARTICLE_PATTERNS: List[Tuple[str, List[str]]] = [
    ("case", [
        r"\bcustodi[ae]\b", r"\bcopertur[ae]\b", r"\bcases?\b", r"\bcovers?\b", r"\bhousse\b",
        r"\bpellicol[ae]\b", r"\bvetro temp[ea]rato\b", r"\bsalvaschermo\b",
        r"\bpanzerglass\b", r"\bprotezion[ei]\s+(?:lo\s+)?schermo\b",
        r"\bidrogel\b", r"\bhydrogel\b", r"\bsportenzia\b",
        r"\bcav[oi]\s+(?:di\s+)?(?:ricarica|carica|caricatore|usb|dati)\b",
        r"\bcaricatore\b", r"\bcaricabatteri[ae]\b", r"\busb[\s-]*c?\s*\d*m\b",
        r"\badattatore\b", r"\baccessorio\s+orologio\b",
        r"\bflow\s+link\b", r"\bchiavetta\s+usb\b", r"\bant\+?\s*usb\b", r"\bc[aâ]ble\b",
        r"\blent[ei]\s+(?:di\s+)?ricambio\b", r"\breplacement\s+lens\b", r"\blent[ei]\s+occhiali\b",
        r"\btappetino\b", r"\bcorpetto\s+rullo\b", r"\bcorps\s+cassette\b", r"\bcorpo\s+ruota\s+libera\b",
    ]),
    ("mount", [
        r"\bsupport[oi]\b", r"\bstaff[ae]\b", r"\bmounts?\b(?!\s+to\s+coast)", r"\bstaffetta\b", r"\bportaborracc(?:ia|e|ie)\b",
        r"\bflush\s+out\s+front\b", r"\bextended\s+out\b"
    ]),
    ("strap", [
        r"\bcinturin[oi]\b", r"\bstraps?\b", r"\bwristband\b", r"\bbraccialetto\b", r"\bbracelet\b",
        r"\bquickfit\b", r"\bcinghia\s+(?:vantage|pacer|grit|ignite|garmin|forerunner|fenix|orologio)\b",
        r"\b(?:pacer|vantage|instinct|fenix|forerunner)\b.*\b(?:18|20|22|24|26)\s*mm\b.*\b(?:tessuto|silicone|serie|nylon|pelle|band)\b",
    ]),
    ("pack", [
        r"\bpacks?\b", r"\bbundles?\b", r"\bset\b", r"\bkit\b", r"\bcoppia\b", r"\bduo\b"
    ]),
    ("sensor", [
        r"\bfascia\s+cardiofrequenzimetr[oi]\b",
        r"\bfascia\s+cardio\b", r"\bfascia\s+toracic[ae]\b", r"\bfascia\s+da\s+braccio\b", r"\bfascia\s+hrm\b", r"\bhrm\b",
        r"\bsensore\s+(?:di\s+)?(?:frequenza\s+cardiaca|cardio|cardiaco|velocit|cadenza|potenza|falcata)\b",
        r"\bmisuratore\s+(?:di\s+)?(?:frequenza\s+cardiaca|potenza)\b",
        r"\bcardiofrequenzimetr[oi]\b(?=.*\b(?:fascia|toracic|braccio|coros|hrm|belt|strap|h10|h9|h303|h603|h613|h803|h808|hr50|hr70|tickr|trackr|verity|oh1|shrm|beat|myzone)\b)",
        r"\bmonitor\s+(?:della\s+)?frequenza\s+cardiaca\b", r"\bcoros\s+beat\b",
        r"\bspeed\s+sensor\b", r"\bcadence\s+sensor\b", r"\bheart\s+rate\s+monitor\b",
        r"\btrackr\s+hr\b", r"\btickr\b", r"\bpolar\s+(?:h10|h9|verity|oh1)\b",
        r"\b(?:hrm[\s-]*(?:200|600|pro|dual|fit|swim|run|tri|belt))\b",
        r"\b(?:magene\s+h\d{3}|coospo\s+(?:h\d{3}\w*|hw\d+)|igpsport\s+hr\d+|suunto\s+(?:smart\s+h(?:eart|eat)\s+rate|shrm\d*)|hammerhead\s+(?:fascia|heart\s+rate)|coros\s+(?:hrm|pod\s*2?|heart\s+rate)|running\s+dynamics\s+pod|stryd\b|favero\s+assioma|rally\s+(?:rs|rk|xc)\d+)\b",
        r"\banello\s+connesso\b", r"\bhelio\s+ring\b", r"\bsmart\s*ring\b", r"\boura\s+ring\b",
    ]),
    ("cycling", [
        r"\bciclocomputer\b", r"\bbike\s+computer\b", r"\bcontachilometri\b", r"\bcontatore\b",
        r"\bgarmin\s+edge\b", r"\bedge\s+(?:130|530|540|550|830|840|1030|1040|1050|explore|mtb)\b",
        r"\bwahoo\s+elemnt\b", r"\bbryton\b", r"\bigpsport\b(?!.*\bverun\b)",
        r"\bcoros\s+dura\b", r"\bmagene\s+c\d{3}\b", r"\bcoospo\s+b[sc]\d+\b", r"\bhammerhead\s+karoo\b",
        r"\bportabici\b", r"\bporte\s+velo\b", r"\bvaria\s+(?:rtl|radar|rct)\b", r"\baria\s+rtl\b",
        r"\bmanubrio\b.*\b(?:ergo|compact|aero|carbon|alluminio|\d{2}[.,]\d\s*mm|strada|gravel|mtb|vibe)\b",
        r"\bdisco\s+freno\b", r"\bpneumatico\s+(?:da\s+)?strada\b", r"\bborsa\s+(?:da\s+)?sella\b",
        r"\bsella\s+(?:da\s+)?(?:bicicletta|bici|b17|cambium)\b", r"\bbrooks\s+england\b",
        r"\bcoperton[ei]\b", r"\bbiciclett[ae]\b", r"\bridley\b", r"\bgravel\b.*\b(?:bike|bici|di2|\d{2})\b",
        r"\bbike\b(?!.*\b(?:short|shirt|biking)\b)", r"\bstrada\b.*\b(?:di2|105|ultegra|dura[\s-]*ace)\b",
        r"\bcyclette\b", r"\bbici\b", r"\bmtb\b(?!.*\b(?:scarp|shoes)\b)", r"\bshimano\b.*\b(?:raggio|cassetta|freno|deragliatore|catena)\b"
    ]),
    ("winter_sports", [
        r"\bsci(?:alpinismo|are)?\b", r"\bsnowboard\b", r"\bscarpon[ei]\s+(?:da\s+)?sci\b",
        r"\bmascher[ae]\s+(?:da\s+)?(?:sci|snow|snowboard|four|revent|redster|floz|spark)\b",
        r"\b(?:atomic|bliz|salomon|rossignol|oakley|smith|uvex|mckinley|poc|giro)\b.*\bmascher[ae]\b",
        r"\blente\s+visor\b", r"\bcasc[oi]\s+(?:da\s+)?sci\b", r"\bski\s+helmet\b",
        r"\bsmith\s+vantage\b", r"\bhead\s+scarpone\b",
        r"\battacch[oi]\s+sci\b", r"\bciaspole\b", r"\bpelli\s+di\s+foca\b", r"\barva\b",
        r"\b(?:freeride|alpine\s+ski|hawx|redster|speedmachine|promachine|hero\s+world\s+cup)\b",
        r"\b(?:giacc[ae]|pantalon[ei]|tuta)\s+(?:da\s+)?(?:sci|neve|snow)\b"
    ]),
    ("outdoor", [
        r"\betrex\b", r"\bgpsmap\b", r"\bmap\s+h1\b", r"\binreach\b",
        r"\bcoperta\s+(?:di\s+)?sicurezza\b",
    ]),
    ("gps_watch", [
        r"\bsmartwatch\b", r"\bsportwatch\b", r"\bforerunner\b",
        r"\bf[eē]nix\s*(?:[56789e]\b|solar|sapphire|pro|amoled|chronos)\b", r"\bgarmin\b.*\bf[eē]nix\b",
        r"\bepix\b",
        r"\binstinct\s*(?:[23e]\b|solar|crossover|tactical|surf|esports|40\s*mm|45\s*mm|50\s*mm)\b(?!.*\b(?:jordan|retro|tacchett|adizero|head|tennis|team)\b)",
        r"\bgarmin\b.*\binstinct\b(?!.*\b(?:coperta|sicurezza|cinturin|22\s*mm)\b)",
        r"\bvenu\b", r"\bv[ií]voactive\b", r"\bv[ií]vosmart\b", r"\bsmartband\b",
        r"\bdescent\s+g\d\b", r"\bgarmin\s+(?:enduro|marq|tactix|approach|lily|swim|quatix)\b",
        r"\bcardiofrequenzimetr[oi]\b(?!.*\b(?:coros\s+beat|fascia|toracic|braccio|cavo|usb|belt|strap|hrm|h10|h9|h303|h603|h613|h803|h808|hr50|hr70|tickr|trackr|verity|oh1|shrm|myzone)\b)",
        r"\bapple\s+watch\b", r"\bhuawei\s+(?:watch\s+gt|band)\b",
        r"\b(?:igpsport\s+verun|verun\s+gps)\b",
        r"\bt[\s-]?rex\s*\d\b", r"\bamazfit\b(?!.*\b(?:anello|ring|helio\s+ring|cinturin|strap)\b)",
        r"\bcoros\s+(?:pace|apex|vertix|nomad|activity\s+tracker)\b",
        r"\bpolar\s+(?:vantage|pacer|grit|ignite|unite|sportwatch|street\s+x)\b",
        r"\bsuunto\s+(?:race|vertical|9|peak|run|ocean|core|7)\b",
        r"\borologi[o]?\b(?!.*\b(?:casio|g[\s-]*shock|gma[\s-]|baby[\s-]*g|edifice|nixon|komono|swatch|fossil|sector|citizen|seiko|accessorio|cavo|caricatore|ahead\s+clock|by\.?schulz)\b)"
    ]),
    ("nutrition", [
        r"\bgel\s+energetic[oi]\b", r"\bbevand[ae]\s+energetic[ae]\b", r"\bisotonic[aoe]?\b", r"\bpowder\s+iso\b",
        r"\benervit\b", r"\bisocarb\b", r"\bbarrett[ae]\b",
        r"\bmaltodestrin[ae]\b", r"\bsali\s+minerali\b", r"\bmaurten\b", r"\b226ers\b",
        r"\bintegrator[ei]\b", r"\bwhey\b", r"\bproteine?\b", r"\beletr?oliti\b", r"\bcreatina\b", r"\bomega\s*3\b", r"\baminoacid[io]?\b"
    ]),
    ("hydration", [
        r"\bzain[oi]\b", r"\bbackpack\b", r"\bduffel\b", r"\bborson[ei]\b",
        r"\bactive\s+skin\b", r"\badv\s+skin\b", r"\bsoft\s*flask\b",
        r"\bflask\b", r"\bborracc(?:ia|e|ie)\b", r"\bsacca\s+idrica\b", r"\bcamelbak\b",
        r"\bbottle\b", r"\bgilet\s+(?:da\s+)?(?:trail|idratazione|running|corsa)\b"
    ]),
    ("swim", [
        r"\bocchialin[oi]\b", r"\bocchial[ie]\s*(?:da\s*)?nuoto\b", r"\bcuffi[ae]\s*(?:da\s*)?nuoto\b",
        r"\bcostum[ei]\s*(?:da\s*)?bagno\b", r"\bcostum[ei]\s*(?:da\s*)?nuoto\b", r"\bboxer\s*(?:da\s*)?bagno\b",
        r"\bslip\s*(?:da\s*)?bagno\b", r"\bfastskin\b", r"\bopenwater\b",
        r"\bcobra\s+ultra\b", r"\bpinn[ae]\s*(?:da\s*)?nuoto\b", r"\btavolett[ae]\s*(?:da\s*)?nuoto\b",
        r"\bboccaglio\b", r"\bmuta\b", r"\bneoprene\b", r"\baquasphere\b", r"\barena\b.*\b(?:nuoto|swim|swipe|mirror|python|tracks|air|costume)\b",
        r"\bspeedo\b.*\b(?:nuoto|swim|biofuse|futura|fastskin|vengeance|aquapulse|costume|bagno)\b",
        r"\btyr\b.*\b(?:nuoto|swim|ops)\b", r"\bnike\s+swim\b"
    ]),
    ("eyewear", [
        r"\bocchial[ie]\b", r"\bsunglasses\b",
        r"\bsutro\b", r"\bjawbreaker\b", r"\bradar\s+ev\b", r"\bshow\s+x\d\b"
    ]),
    ("racket", [
        r"\bracchett[ae]\s*(?:da\s*)?(?:padel|pickleball)\b", r"\bpala\s*(?:da\s*)?padel\b",
        r"\bfenix\s+(?:iii|iv|pro|3|4)\s+\d{1,2}k\b", r"\bsiux\b.*\b(?:carbon|12k|3k|18k|fenix|electra|diablo|pegasus)\b",
        r"\bjuan\s+lebron\b(?!.*\b(?:scarp|shoes?|bors|zain|paletero|magli|short|calz|t-?shirt|trucker|cappellin)\b)",
        r"\bpickleball\b(?!.*\b(?:pallin|ball|borsa|zaino|scarp)\b)",
        r"\b(?:vertex|hack|at10|ml10|metalbone|adipower|technical\s+viper|air\s+viper|counter\s+viper)\b(?!.*\b(?:scarp|shoes?|vibram|bors|zain|paletero|magli|short|calz)\b)",
        r"(?<!\bslam\s)(?<!\bsonicsmash\s)(?<!\bcrazyquick\s)(?<!\bjet\s)\bpadel\b(?!.*\b(?:pallin[ae]|ball|tub[oi]|overgrip|grip|nastro|tape|protezione|bors[ae]|borson|zain[oi]|paletero|wallet|scarp[ae]|shoes?|magli[ae]|short|pantalon|calz[ae]|cappellin|visier|telo|asciugaman|portachiavi|polsin|fascia|sonicsmash|slam\s+padel|vibram|clay|all[\s-]*court|tutte[\s-]*superfici|crazyquick|jet\s+mach|jet\s+viva|solution\s+speed|gel[\s-]*challenger|gel[\s-]*game)\b)",
    ]),
    ("tennis", [
        r"\bracchett[ae]\s*(?:da\s*)?tennis\b", r"\btelaio\s+tennis\b",
        r"\bpure\s+(?:drive|aero|strike)\b(?!.*\b(?:bors|zain|cord|pallin)\b)",
        r"\bpro\s+staff\b", r"\bblade\s+(?:98|100|v\d)\b",
        r"\bezone\b", r"\bvcore\b", r"\bpercept\b", r"\bt-?fight\b",
        r"\bhead\b.*\binstinct\s+(?:team|mp|pwr|lite)\b",
        r"^(?!.*\b(?:scarp[ae]|shoes?|sneakers?|pantaloncin[oi]|shorts|gonna|magli[ae]|t-?shirts?|tshirt|canott[ae]|calz[ae]|fascia|polsin|bors[ae]|zain[oi]|pallin[ae]|overgrip|cord[ae]|matass|antivibr)\b).*\btennis\b"
    ]),
    ("basketball", [
        r"\b(?:pallon[ei]\s*(?:da\s*)?basket|canestro|tabellone\s+basket|spalding|molten)\b",
        r"\b(?:canott[ae]|magli[ae])\s*(?:nba|basket)\b", r"\bway\s+of\s+wade\b",
        r"^(?!.*\b(?:scarp[ae]|shoes?|sneakers?|pantaloncin[oi]|shorts|magli[ae]|felp[ae]|calz[ae])\b).*\b(?:basket(?:ball)?|pallacanestro)\b"
    ]),
    ("trainer", [
        r"\bsmart\s*trainer\b", r"\bhome\s*trainer\b", r"\brull[oi]\s+(?:bici|interattiv|smart|allenamento|ciclismo|direto|suito|flux|neo|kickr)\b",
        r"\bkickr\b(?!.*\b(?:tappetino|mat|cassette|corpetto|adattatore|desk|climb|headwind)\b)",
        r"\btacx\s+(?:flux|neo|boost|galaxia|antares)\b(?!.*\b(?:tappetino|mat|corpetto)\b)",
        r"\belite\s+(?:suito|direto|justo|tuo|qubo|arion|avanti)\b(?!.*\b(?:corpetto|cassette|tappetino|band)\b)",
    ]),
    ("football_boots", [
        r"\bscarp[ae]\s*(?:da\s*)?calcio\b", r"\bscarp[ae]\s*(?:da\s*)?calcetto\b",
        r"\bscarpin[oi]\b", r"\bcalcetto\b", r"\bfutsal\b",
        r"\btop\s+sala\b", r"\btop\s+flex\b",
        r"\b(?:mercurial|superfly|vapor|tiempo|phantom|predator|copa\s*(?:pure|gloro|mundial)|kaiser\s*5|future\s*[789]|magnetico|f50|king\s+(?:ultimate|pro|match))\b",
        r"\b(?:fg|ag|mg|sg|tf|turf|indoor)\b.*\b(?:calcio|futsal|match|league|academy|pro|elite|select)\b",
        r"\b(?:calcio|futsal|magnetico|predator|mercurial|tiempo|phantom|morelia)\b.*\b(?:fg|ag|mg|sg|tf|turf|indoor)\b",
    ]),
    ("jacket", [
        r"\bgiacc(?:a|he)\b", r"\bgiubbin[oi]\b", r"\bgiubbott[oi]\b", r"\bjackets?\b", r"\bjkt\b",
        r"\bantivento\b", r"\bwindbreaker\b", r"\bwindstopper\b", r"\bgilet\b", r"\bvest\b",
        r"\bsmanicat[aoe]\b", r"\banorak\b", r"\bshell\b", r"\bpiumin[oi]\b", r"\bcappott[oi]\b", r"\bparka\b",
        r"\bbetter\s+sweater\b", r"\bdown\s+hooded\b", r"\b2[\.,]5\s*layer\b"
    ]),
    ("socks", [
        r"\bcalz[ae]\b", r"\bcalzin[oi]\b", r"\bsocks?\b", r"\bcopriscarpe\b", r"\bshoecover\b",
        r"\bcushioned\s+ankle\b", r"\bgambalett[io]\b", r"\blight\s+crew\b"
    ]),
    ("pants", [
        r"\bpantalon[ie]\b", r"\bpantaloncin[oi]\b", r"\bshorts?\b", r"\btights?\b",
        r"\bleggings?\b", r"\bcapri\b", r"\bcalzamagli[ae]\b", r"\bbermuda\b", r"\bsprinter\b",
        r"\bcorsar[oi]\b", r"\bbib\b",
        r"\btrack\s*pants?\b", r"\bsweatpants?\b", r"\bjoggers?\b",
        r"\bsalopette\b", r"\btuta\s+gara\b", r"\bciclista\s+seamless\b", r"\bcoscial[ei]\b",
        r"\bgonn[ae]\b", r"\bskirts?\b", r"\b2\s*in\s*1\b", r"\b2in1\b",
        r"(?<![\.,\d])\b[234579]\s*(?:inch|in\b|''|\´\´)", r"\badizero\s+pacer\b"
    ]),
    ("top", [
        r"\bmagli[ae]\b", r"\bmagliett[ae]\b", r"\bt-?shirts?\b", r"\bshirts?\b", r"\bcanott[ae]\b",
        r"\bcamic(?:ia|ie)\b",
        r"\bsinglets?\b", r"\bsnglt\b", r"\btank\b", r"\bcrop\b", r"\bcropped\b", r"\btee\b",
        r"\btops?\b(?!\s+(?:sala|flex|ten|gun|strap|load|speed))", r"\bfelp[ae]\b", r"\bhood(?:ie|y)\b", r"\bsweatshirt\b",
        r"\blong[\s-]*sleeve\b", r"\blongsleeve\b", r"\bpile\b", r"\bmaglion[ei]\b", r"\bpullover\b",
        r"\bsweater\b", r"\bshort[\s-]*sleeve\b", r"\bsleeveless\b", r"\bmanic(?:a|he)\s+lung(?:a|he)\b",
        r"\bmanic(?:a|he)\s+cort(?:a|e)\b", r"\bjersey\b", r"\bpolo\b", r"\breggisen[oi]\b", r"\bbra\b",
        r"\b(?:home|away|3rd|third)\s+(?:replica|stadium|match)\b", r"\bsenza\s+maniche\b", r"\bbody\s+\d+\s*cm\b",
        r"\b1\s*[/\s]\s*[24]\s*zip\b", r"\bhalf[\s-]*zip\b", r"\bquarter[\s-]*zip\b", r"\bmezza\s+zip\b",
        r"\bbase[\s-]*layer\b", r"\bpolare?\b(?!.*\b(?:h9|h10|verity|oh1|vantage|pacer|grit|ignite|unite|loop|watch|orologi|cardio|m\d{3})\b)",
        r"\bpolartec\b", r"\bfleece\b", r"\btech\s+fleece\b", r"\bdri[\s-]*fit\s+park\b",
        r"\bwolf\s+(?:grid|tree)\b", r"\bcanwell\s+glacier\b", r"\bradical\s+airflow\b"
    ]),
    ("gear", [
        r"\btheragun\b", r"\bpistola\s+(?:per\s+)?massaggi\b", r"\bstimolatore\s+muscolare\b",
        r"\brull[oi]\s+massagg\w*\b", r"\bfoam\s*roller\b",
        r"\bcasc(?:o|hi)\b", r"\bhelmet\b", r"\bmips\b", r"\bcappellin[oi]\b", r"\bcappell[oi]\b", r"\bcap\b",
        r"\bberr+ett[oi]\b", r"\bbeanie\b", r"\bvisier[ae]\b", r"\bfasci[ae]\b",
        r"\bguant[oi]\b", r"\bgloves?\b", r"\bscaldacollo\b", r"\bgirocollo\b", r"\bneckwear\b",
        r"\bscialle\b", r"\bsciarpa\b", r"\bscaldamani\b", r"\bpolsin[oi]\b", r"\bmanicotti\b", r"\bgambali\b",
        r"\btelo\b", r"\basciugaman[oi]\b", r"\bmanubri[o]?\b", r"\bkettlebell\b",
        r"\bcintur[ae]\b", r"\bbastoncini\b", r"\bshampoo\b", r"\bsterzo\b",
        r"\bpignoni\b", r"\bguarnitura\b", r"\bpedal[ei]\b",
        r"\bnippl[oi]\b", r"\btacchett[aei]\b", r"\bparastinchi\b", r"\bginocchier[ae]\b", r"\bgomitier[ae]\b",
        r"\bpallone\b", r"\bpallin[ae]\b", r"\btub[oi]\b.*\b(?:padel|tennis|ball|pallin)\b", r"\bovergrip\b",
        r"\barmband\b", r"\bporta\s*smartphone\b", r"\bslip\b(?!.*\bins\b)", r"\bboxer\b",
        r"\bciabatt[ae]\b", r"\badilette\b", r"\binfradito\b", r"\bklapki\b", r"\bslide[s]?\b(?!.*\b(?:recovery|ora|reelax)\b)",
        r"\bignite\s+(?:pro|select)\b", r"\brollerblade\b", r"\bruote\s+dei\s+pattini\b",
        r"\bcasio\b", r"\bg[\s-]*shock\b", r"\bgma[\s-]", r"\bnixon\b", r"\bkomono\b",
        r"\bthermonet\b", r"\bmarsupi[oi]\b", r"\brun\s+belt\b", r"\btravel\s+bag\b", r"\bpaletero\b",
        r"\b(?:shokz|aftershokz|openrun|openswim|openfit|opendots|openmove|opencomm|suunto\s+(?:wing|sonic|spark))\b",
        r"\b(?:cuffi[ae]|auricolar[ei]|conduzione\s+ossea|bone\s+conduction)\b",
        r"\b(?:lampad[ae]\s+frontali?|headlamp|torcia\s+frontale)\b",
        r"\b(?:elettrostimolator[ei]|compex|normatec|recoveryair|jetboots|reboots)\b",
        r"\b(?:bilanci[ae]\s+(?:smart|conness|impedenz)|body\s+scan|garmin\s+index)\b",
    ]),
    ("shoes", [
        r"\bscarp[ae]\b", r"\bshoes?\b", r"\bchaussures?\b", r"\bschuhe\b", r"\bsneakers?\b", r"\bcalzatur[ae]\b", r"\bfootwear\b",
        r"\btrainers?\b", r"\bplimsolls?\b", r"\bslip[\s-]*ons?\b", r"\bmocassins?\b", r"\bloafers?\b", r"\bmules?\b", r"\bclogs?\b",
        r"\bstival[ie]\b", r"\bstivalett[oi]\b", r"\bchiodat[ae]\b",
        r"\bscarpon[ie]\b", r"\bscarpett[ae]\b", r"\bcharged\s+vantage\b", r"\bbig3\b",
        r"\b(?:adistar|superstar|stan\s+smith|gazelle|samba|spezial|bw[\s-]*army|handball|campus|forum|sl[\s-]*72|cortez|blazer|killshot|club[\s-]*c|speedcat|palermo|suede|rs[\s-]*x|shox|air\s+max|air\s+force|air\s+jordan\s+\d+|jordan\s+\d+|vomero|pegasus|structure\s+(?:\d{2}|plus)|mind\s*001|zoom\s+fly|rival\s+fly|winflo|ultraboost|supernova|adizero|boston|duramo|runfalcon|galaxy|hyperboost|hyperwarp|velociti|kype|morelia|chuck\s+taylor|all\s+star|slip[\s-]*ins|suola|gel[\s-]?(?:nimbus|kayano|cumulus|pulse|excite|contend|venture|sonoma|trabuco|resolution|nyc|1130)|gt[\s-]?(?:1000|2000)|noosa\s+tri|novablast|superblast|court\s*ff|solution\s+speed|barricade|madrix|wave\s+(?:rider|sky|inspire|horizon|rebellion|daichi|lightning|momentum)|clifton|bondi|rincon|arahi|speedgoat|mach\s*\d|ghost\s*\d+|glycerin|adrenaline|cascadia|endorphin|kinvara|peregrine|triumph|cloudmonster|cloudsurfer|cloudrunner|cloudboom|cloudstratus|cloudflow|cloud\s*6|rebel\s*v\d|1080|880|860|574|550|990|9060|1906|2002r|xt[\s-]*6|hierro|deviate\s+nitro|velocity\s+nitro|magnify\s+nitro|foreverrun|lone\s+peak|torin|olympus|bushido|ultra\s+raptor|speedcross|sense\s+ride|ultra\s+glide|prodigio|experience\s+wild|fwd\s+via|roger\s+pro|sonicsmash|slam\s+padel|supertrac|kinabalu|pursuit\s+ride|spectur|alphafly|vaporfly|metaspeed|zoom\s+victory|nike\s+victory)\b"
    ])
]

TECH_FABRICS = [
    "dri-fit adv", "dri-fit", "dri fit", "drifit", "aeroready", "heatgear", "coldgear",
    "iso-chill", "climalite", "therma-fit", "tech fleece", "climacool", "air zoom",
    "air", "gel", "fuelcell", "fresh foam x", "fresh foam", "super comp", "supercomp"
]

STOPWORDS = {
    "scarpe", "scarpa", "shoes", "shoe", "sneakers", "calzature", "footwear", "running", "corsa", "asfalto",
    "uomo", "uomini", "donna", "donne", "unisex", "adulto", "bambino", "bambina", "junior", "ragazzo", "ragazza",
    "m", "w", "men", "women", "mens", "womens", "wmns", "zm",
    "smartwatch", "orologio", "gps", "multisport", "multifunzione", "sportivo", "sportiva", "sportive", "sportivi",
    "competizione", "visiera",
    "cardiofrequenzimetro", "ciclocomputer", "neutre", "neutri", "ammortizzate", "ammortizzata",
    "pistola", "massaggi", "stimolatore", "muscolare",
    "custodia", "silicone", "housse", "cover", "pack", "bundle", "kit", "cinturino", "strap",
    "allenamento", "palestra", "training", "workout", "fitness",
    "performance", "sportswear", "originals", "athletics", "athletic", "road", "size", "taglia",
    "per", "di", "con", "e", "the", "in", "de", "ed", "da", "a", "la", "il", "le", "un", "una",
    "nero", "nera", "neri", "nere", "grigio", "grigia", "grigi", "grigie", "bianco", "bianca", "bianchi", "bianche",
    "rosso", "rossa", "rossi", "rosse", "blu", "giallo", "gialla", "gialle", "fluor", "verde", "verdi", "rosa", "viola",
    "beige", "arancione", "azzurro", "azzurra", "argento", "oro", "bordeaux", "turchese", "corallo",
    "militare", "lilla", "acqua", "oliva", "chiaro", "scuro", "multicolore", "multicolor",
    "naval", "cobalt", "whitestone", "mist", "lime", "menta",
    "silver", "white", "black", "grey", "anthracite", "smoke", "core"
}

_AMBIGUOUS_BRANDS = {"scarpa", "elite", "on", "head", "polar"}
_PRIMARY_BRANDS = [b for b in KNOWN_BRANDS if b not in _AMBIGUOUS_BRANDS]
_PRIMARY_BRAND_PATTERNS: List[Tuple[str, re.Pattern]] = [
    (b, re.compile(rf"\b{re.escape(b)}\b")) for b in _PRIMARY_BRANDS
]
_PRIMARY_BRAND_PATTERNS_DESC: List[Tuple[str, re.Pattern]] = [
    (b, re.compile(rf"\b{re.escape(b)}\b"))
    for b in sorted(_PRIMARY_BRANDS, key=len, reverse=True)
]
_COMPILED_NON_SPORT_JUNK: List[re.Pattern] = [re.compile(p) for p in NON_SPORT_JUNK_PATTERNS]
_COMPILED_ARTICLE_PATTERNS: List[Tuple[str, List[re.Pattern]]] = [
    (atype, [re.compile(p) for p in patterns]) for atype, patterns in ARTICLE_PATTERNS
]
_TECH_FABRIC_PATTERNS: List[re.Pattern] = [
    re.compile(rf"\b{re.escape(tf)}\b")
    for tf in sorted(TECH_FABRICS, key=len, reverse=True)
    if tf not in ("super comp", "supercomp")
]

_GENDER_JUNIOR_RE = re.compile(r"\b(bambin[oiae]|junior|jr|kids?|children|child|youth|boys?|girls?|ragazz[oiae])\b")
_GENDER_GS_RE = re.compile(r"\bgs\b")
_SKI_GS_CONTEXT_RE = re.compile(
    r"\b(sci|ski|slalom|atomic|rossignol|fischer|nordica|volkl|völkl|head|blizzard|elan|dynastar|s/?race)\b"
)
_GENDER_FEMALE_RE = re.compile(
    r"(?:\b(?:donna|donne|woman|women|womens|wmns|femme|lady|ladies|damen|mujer|w)\b|/(?:donna|woman|women|womens|wmns|femme)/)"
)
_GENDER_MALE_RE = re.compile(
    r"(?:\b(?:uomo|uomini|men|mens|homme|herren|hombre|m)\b|/(?:uomo|men|mens|homme)/)"
)
_SPLIT_DASH_RE = re.compile(r"\s+[-–—|]\s+")
_APPLE_WATCH_RE = re.compile(r"\bapple\s+(?:watch|series\s+\d+)\b")
_EDGE_MODEL_RE = re.compile(r"\bedge\s+(?:130|530|540|550|830|840|1030|1040|1050|explore|mtb)\b")
_FALLBACK_SHOE_HINT_RE = re.compile(
    r"\b(run|running|runner|trail|gore[\s-]*tex|gtx|maratona|crossfit|hyrox|mtb\s*boa|flat\s*pedal|gravel\s*\w*\s*lace)\b"
)
_HALF_ZIP_RE = re.compile(r"\b1\s*/\s*2\s*(?:di\s+)?zip\b", flags=re.IGNORECASE)
_QUARTER_ZIP_RE = re.compile(r"\b1\s*/\s*4\s*(?:di\s+)?zip\b", flags=re.IGNORECASE)
_LONG_SLEEVE_RE = re.compile(r"\ba\s+maniche\s+lunghe\b|\bmaniche\s+lunghe\b", flags=re.IGNORECASE)
_SHORT_SLEEVE_RE = re.compile(r"\ba\s+maniche\s+corte\b|\bmaniche\s+corte\b", flags=re.IGNORECASE)
_NUM_VERSION_JOIN_RE = re.compile(r"\b(860|880|1080)\s*(v\d{1,2})\b", flags=re.IGNORECASE)
_MULTI_NUM_SHOE_BASE_RE = re.compile(r"^(?:1000|2000|1080|880|860|3d)$")
_SECOND_GEN_NUM_RE = re.compile(r"^(?:v\d{1,2}|\d{1,2}|ii|iii|iv|vi|vii|viii|ix|x)$")
_V_GEN_RE = re.compile(r"^v\d{1,2}$")
_SKU_CODE_RE = re.compile(r"\b[A-Za-z0-9]{4,10}[-_][A-Za-z0-9]{2,6}\b")
_ALNUM_WORD_RE = re.compile(r"\b[a-zA-Z0-9]+\b")
_GORETEX_RE = re.compile(r"\bgore[\s-]*tex\b|\bgoretex\b")
_SUPERCOMP_RE = re.compile(r"\bsuper\s+comp\b")
_GARA_STRADA_RE = re.compile(r"\bgara\s+su\s+strada\b")
_TWO_IN_ONE_RE = re.compile(r"\b2\s*(?:in\s*)?1\b")
_OPT_ZOOM_MODEL_RE = re.compile(r"\b(?:air\s+)?(?:zoom|zm)\s+(pegasus|vomero|structure|winflo)\b")
_PARENS_RE = re.compile(r"[()]")
_PUNCT_RE = re.compile(r"[^\w\s]")
_LONG_DIGITS_RE = re.compile(r"^\d{6,}$")
_URL_GARMENT_HINTS: List[Tuple[str, re.Pattern]] = [
    ("halfzip", re.compile(r"(?:half[\-_]?zip|1[\-_]2[\-_]z|quarter[\-_]?zip|1[\-_]4[\-_]z)")),
    ("longsleeve", re.compile(r"(?:long[\-_]?sleeve|ls[\-_]tee|manica[\-_]lunga|[\-_]ls(?:[\-_]|$))")),
    ("tank", re.compile(r"(?:^|[\-_])(?:tank|singlet|canotta)(?:[\-_]|$)")),
    ("tshirt", re.compile(r"(?:t[\-_]?shirt|short[\-_]?sleeve|[\-_]tee(?:[\-_]|$)|[\-_]t[\-_][mw](?:[\-_]|$)|maglietta|[\-_]jsy(?:[\-_]|$))")),
    ("hoodie", re.compile(r"(?:^|[\-_])(?:sweatshirt|hoodie|felpa|fleece)(?:[\-_]|$)")),
    ("vest", re.compile(r"(?:^|[\-_])(?:vest|gilet|smanicato)(?:[\-_]|$)")),
    ("jacket", re.compile(r"(?:^|[\-_])(?:rain[\-_]?jacket|windbreaker|jacket|giacca|anorak)(?:[\-_]|$)")),
    ("leggings", re.compile(r"(?:^|[\-_])leggings?(?:[\-_]|$)")),
    ("tights", re.compile(r"(?:^|[\-_])(?:tights?|tight[mw]|calzamaglia)(?:[\-_]|$)")),
    ("shorts", re.compile(r"(?:^|[\-_])(?:shorts?|pantaloncini)(?:[\-_]|$)")),
    ("pants", re.compile(r"(?:^|[\-_])(?:pants|pantalone|pantaloni|jogger)(?:[\-_]|$)")),
    ("socks", re.compile(r"(?:^|[\-_])(?:socks?|calze|calzini)(?:[\-_]|$)")),
    ("cap", re.compile(r"(?:^|[\-_])(?:cap|cappellino)(?:[\-_]|$)")),
    ("beanie", re.compile(r"(?:^|[\-_])(?:beanie|berretto)(?:[\-_]|$)")),
    ("gloves", re.compile(r"(?:^|[\-_])(?:gloves?|guanti)(?:[\-_]|$)")),
    ("backpack", re.compile(r"(?:^|[\-_])(?:backpack|zaino)(?:[\-_]|$)")),
]
_GARMENT_NOUN_TOKENS = {
    "halfzip", "longsleeve", "lunga", "corta", "sleeve", "tank", "singlet", "canotta",
    "tshirt", "shirt", "tee", "maglia", "maglietta", "camicia", "hoodie", "sweatshirt",
    "felpa", "fleece", "pile", "vest", "gilet", "smanicato", "jacket", "giacca", "anorak",
    "leggings", "legging", "tights", "tight", "calzamaglia", "shorts", "short", "pantaloncini",
    "pants", "pantalone", "pantaloni", "jogger", "joggers", "socks", "sock", "calze", "calzini",
    "cap", "cappellino", "beanie", "berretto", "gloves", "guanti", "backpack", "zaino",
    "bra", "reggiseno", "jsy", "jersey", "polo", "corsaro", "gonna", "skirt", "salopette", "bib",
}
_FOOTBALL_TIER_TOKENS = ("elite", "pro", "league", "academy", "club")
_FOOTBALL_SOLE_TOKENS = ("fg", "ag", "tf", "sg", "mg", "ic", "in")
_SHOE_CUT_TOKENS = ("low", "mid", "high")
_GENERIC_SLUG_NOISE = {
    "p", "it", "en", "products", "product", "mp", "scarpe", "scarpa", "da", "corsa", "running",
    "trail", "uomo", "donna", "unisex", "men", "mens", "women", "womens", "wmns", "man", "woman",
    "shoe", "shoes", "sneaker", "sneakers", "m", "w", "html", "htm", "www", "com", "eu", "net",
    "f", "s", "a", "b", "c", "d", "e", "g", "h", "i", "j", "k", "l", "n", "o", "q", "r", "t", "u", "v", "x", "y", "z",
}
_APPAREL_NO_SHOE_RE = re.compile(
    r"\b(magli[ae]|magliett[ae]|camic(?:ia|ie)|t[\s-]*shirt|tshirt|pantaloncin[oi]|pantalon[ie]|shorts?|corsar[oi]|salopette|bib|2\s*inch|giacc(?:a|he)|smanicat[aoe]|canott[ae]|singlet|felp[ae]|hoodie|calz[ae]|calzin[oi]|gonn[ae]|berrett[oi]|cappellin[oi]|zain[oi]|scaldacollo)\b"
)
_AMBIGUOUS_SHOE_MODEL_KEYS = {"ride", "guide", "launch", "challenger", "mach", "infinity", "edge", "boston", "excite"}
_SUB_BRAND_MODEL_KEYS = {
    "acg", "nikecourt", "nikelab", "nikeskims", "dri-fit", "therma-fit", "aeroswift", "tech fleece",
    "terrex", "adizero", "adi365", "clima365", "own the run",
    "s/lab", "s-lab", "bonatti", "sense aero", "cross run",
    "zeroweight", "active warm", "warmalite", "fujitrail",
}
_FOOTBALL_EXPLICIT_RE = re.compile(r"\b(calcio|calcetto|futsal|scarpin[oi]|fg|ag|tf|sg|mg)\b")
_NON_FOOTBALL_CUE_RE = re.compile(r"\b(trail|running|corsa|pegasus|vomero|vaporfly|alphafly|nikecourt|tennis|padel|acg)\b")
_CLUSTER_GENERIC_PREFIX_WORDS = {
    "maglia", "maglietta", "tshirt", "manica", "lunga", "corta", "giacca", "smanicato",
    "pantaloni", "pantaloncini", "corti", "scarpe", "top", "vento", "impermeabile",
    "outdoor", "trail", "tecnica", "termica", "intima", "intimo"
}
_ICONIC_MODEL_PATTERNS: List[Tuple[str, str, re.Pattern]] = [
    (model_sub, brand_name, re.compile(rf"\b{re.escape(model_sub)}\b"))
    for model_sub, brand_name in ICONIC_MODEL_BRANDS.items()
]
_GENERIC_TITLE_WORDS = STOPWORDS.union(
    {"running", "corsa", "trail", "asics", "nike", "adidas", "mizuno", "brooks", "hoka", "altra", "new", "balance", "saucony", "on"}
)
_DIGIT_RE = re.compile(r"\d")
_XBIONIC_RE = re.compile(r"\bx[\s-]bionic\b")
_TREX_RE = re.compile(r"\bt[\s-]rex\b")
_TSHIRT_RE = re.compile(r"\bt[\s-]shirt\b")
_WORD_SCARPA_RE = re.compile(r"\bscarpa\b")
_WORD_ELITE_RE = re.compile(r"\belite\b")
_WORD_ON_RE = re.compile(r"\bon\b")
_WORD_HEAD_RE = re.compile(r"\bhead\b")
_WORD_POLAR_RE = re.compile(r"\bpolar\b")


class ProductNormalizer:
    """
    Advanced Anti-Mismatch Engine:
    Categorizes article types, extracts exact model versions, eliminates accessories
    from device clusters, and dynamically rejects price outliers.
    """

    @staticmethod
    def extract_gender(title: str, url: str = "") -> str:
        """Detect gender category from text or URL."""
        combined = f"{title} {url}".lower()
        if _GENDER_JUNIOR_RE.search(combined):
            return "Junior"
        if _GENDER_GS_RE.search(combined) and not _SKI_GS_CONTEXT_RE.search(combined):
            return "Junior"
        has_female = bool(_GENDER_FEMALE_RE.search(combined))
        has_male = bool(_GENDER_MALE_RE.search(combined))
        if has_female and has_male:
            return "Uomo | Donna"
        if has_female:
            return "Donna"
        if has_male:
            return "Uomo"
        return "Unisex"

    @staticmethod
    def is_non_sport_junk(title: str) -> bool:
        """Detect non-sporting items (motorcycle armor, marine hardware, foosball tables, costumes)."""
        tl = (title or "").lower()
        return any(pat.search(tl) for pat in _COMPILED_NON_SPORT_JUNK)

    @classmethod
    def _normalize_brand_slug(cls, raw_slug: str) -> Optional[str]:
        """Convert a URL or raw brand slug (e.g. 'under-armour', 'the-north-face') into a clean canonical brand name."""
        s = (raw_slug or "").strip().lower()
        if not s or len(s) < 2:
            return None
        s_decoded = s.replace("%26", "&")
        if s_decoded in STORE_NAMES_LOWER or s_decoded in {
            "uomo", "donna", "bambino", "bambina", "unisex", "sport", "outlet", "promo",
            "brand", "brands", "prodotti", "abbigliamento", "scarpe", "accessori",
            "attrezzature", "tutto", "novita", "saldi", "search",
        }:
            return None
        if s_decoded in BRAND_ALIASES:
            return BRAND_ALIASES[s_decoded]
        spaced = s_decoded.replace("-", " ").replace("_", " ").strip()
        if spaced in BRAND_ALIASES:
            return BRAND_ALIASES[spaced]
        if spaced in _PRIMARY_BRANDS:
            return BRAND_ALIASES.get(spaced, spaced.title())
        return spaced.title()

    @classmethod
    def extract_brand_from_url(cls, url: Optional[str]) -> Optional[str]:
        """Deterministically extract canonical brand from known Italian/EU partner store URL patterns."""
        if not url:
            return None
        u = url.strip().lower()
        # 0. Official mono-brand store domains
        for dom, bname in (
            ("adidas.it/", "Adidas"),
            ("adidas.com/", "Adidas"),
            ("nike.com/", "Nike"),
            ("asics.com/", "Asics"),
            ("brooksrunning.com/", "Brooks"),
            ("hoka.com/", "Hoka"),
            ("salomon.com/", "Salomon"),
            ("newbalance.it/", "New Balance"),
            ("newbalance.com/", "New Balance"),
            ("on.com/", "On"),
            ("on-running.com/", "On"),
            ("puma.com/", "Puma"),
        ):
            if dom in u:
                return bname
        # 1. Cisalfa deterministic brand path segment: /it-it/<brand-slug>/<product>.html
        m_cis = re.search(r"cisalfasport\.it/it-it/([a-z0-9][a-z0-9\-_%&]*)/", u)
        if m_cis:
            return cls._normalize_brand_slug(m_cis.group(1))

        # 2. Prefix-slug stores: match longest known multi-word/single-word brand slug prefix
        slug_match = (
            re.search(r"maxisport\.com/([a-z0-9\-]+)", u)
            or re.search(r"tennis-point\.it/products/([a-z0-9\-]+)", u)
            or re.search(r"tradeinn\.com/[^/]+/it/([a-z0-9\-]+)", u)
            or re.search(r"misterrunning\.com/it/([a-z0-9\-]+)", u)
            or re.search(r"mistertennis\.com/it/([a-z0-9\-]+)", u)
            or re.search(r"oliunid\.it/([a-z0-9\-]+)", u)
            or re.search(r"top4running\.it/p/([a-z0-9\-]+)", u)
            or re.search(r"nencinisport\.it/it/([a-z0-9\-]+)", u)
        )
        if not slug_match:
            return None
        full_slug = slug_match.group(1)
        # Build candidate slugs sorted longest-first (so 'under-armour' beats 'under', 'new-balance' beats 'new')
        candidate_slugs = set(BRAND_ALIASES.keys())
        for b in _PRIMARY_BRANDS:
            candidate_slugs.add(b.replace(" ", "-"))
        for cand in sorted(candidate_slugs, key=len, reverse=True):
            c_slug = re.sub(r"[^a-z0-9]+", "-", cand.lower()).strip("-")
            if len(c_slug) < 2 or c_slug in ("under", "new", "la", "black", "on"):
                continue
            if full_slug == c_slug or full_slug.startswith(c_slug + "-"):
                return cls._normalize_brand_slug(cand)
        return None

    @classmethod
    def detect_category_from_url(cls, url: Optional[str]) -> Optional[str]:
        """Deterministically recover product category from structured partner store URLs (Alltricks, Cisalfa)."""
        if not url:
            return None
        u = url.strip().lower()
        # 1. Alltricks French category segment: /F-<id>-<cat_slug>/
        m_all = re.search(r"alltricks\.it/f-\d+-([^/]+)/", u)
        if m_all:
            cat_slug = m_all.group(1)
            if cat_slug in {"accessoires-electronique"}:
                return "case"
            if cat_slug in {
                "casques", "velos-route-_-cyclocross-_-triathlon", "velos-complets-vtt",
                "pneus-route", "pneus-vtt", "pieces-transmission", "velo-ville_voyage_vtc",
                "cassettes", "plateaux-_-bashs", "pieces-roues", "grips-_-poignees",
                "boitiers-de-pedaliers", "selles", "chambres-a-air", "pedaliers",
                "derailleurs-arriere", "derailleurs-avant", "freins-a-disque",
                "plaquettes-de-frein", "chaines", "potences", "cintres", "tiges-de-selle",
                "fourches", "pedales-automatiques", "pedales-plates", "roues-vtt",
                "roues-route", "eclairage", "compteurs-gps",
            }:
                return "cycling"
            if cat_slug == "nutrition":
                return "nutrition"
            if cat_slug in {"textile-bas", "cuissards-_-collants", "pantalons-_-shorts"}:
                return "pants"
            if cat_slug in {"textile-hauts", "maillots", "tee-shirts-_-polos"}:
                return "top"
            if cat_slug in {"vestes-_-coupe-vent", "vestes"}:
                return "jacket"
            if cat_slug in {"combinaisons-_-maillots-de-bain", "natation"}:
                return "swim"
            if cat_slug in {"masques-_-lunettes", "lunettes"}:
                return "eyewear"
            if cat_slug in {"bidons", "hydratation"}:
                return "hydration"
            if cat_slug in {"bagagerie", "sacs-a-dos"}:
                return "pack"
            if cat_slug == "chaussettes":
                return "socks"
            if cat_slug in {"batons-de-randonnee", "randonnee", "camping-_-bivouac"}:
                return "outdoor"
            if cat_slug in {"chaussures-running", "chaussures-trail", "chaussures-vtt", "chaussures-route", "chaussures-randonnee", "chaussures"}:
                return "shoes"

        # 2. Cisalfa structured item-slug prefix: /it-it/<brand>/<item-prefix>-...
        m_cis = re.search(r"cisalfasport\.it/it-it/[^/]+/([^/]+)\.html", u)
        if m_cis:
            item_slug = m_cis.group(1)
            if re.match(r"^scarpe-calcio-", item_slug):
                return "football_boots"
            if re.match(r"^(scarpe-|sneakers-|scarponcini-|stivaletti-)", item_slug):
                return "shoes"
            if re.match(r"^(t-shirt|maglia|felpa|canotta|bra-|top-|polo-|cardigan-|camicia-|body-|dolcevita-|maglione-)", item_slug):
                return "top"
            if re.match(r"^(giacca|piumino|parka|gilet|smanicato|giubbotto|bomber|k-way|guscio|softshell|pile-)", item_slug):
                return "jacket"
            if re.match(r"^(pantalone|pantaloni|pantaloncini|short-|shorts-|fuseaux|leggings|tights|bermuda|jeans|pinocchietto|gonna-)", item_slug):
                return "pants"
            if re.match(r"^(zaino|borsone|borsa-|marsupio|sacca-|trolley-|tracolla-)", item_slug):
                return "pack"
            if re.match(r"^(calze-|calzini-)", item_slug):
                return "socks"
            if re.match(r"^(costume|bikini|occhialini-piscina|cuffia-piscina)", item_slug):
                return "swim"
            if re.match(r"^(occhiali-|maschera-)", item_slug):
                return "eyewear"
            if re.match(r"^(cinturino-)", item_slug):
                return "strap"
            if re.match(r"^(accessorio-orologio-)", item_slug):
                return "case"
            if re.match(r"^(guanti-)", item_slug):
                return "gear"
            if re.match(r"^(telaio-tennis-)", item_slug):
                return "tennis"
            if re.match(r"^(racchetta-)", item_slug):
                return "racket"
            if re.match(r"^(casco-sci|scarponi-sci|sci-|snowboard-|attacchi-sci|bastoncini-sci)", item_slug):
                return "winter_sports"
            if re.match(r"^(casco-bici|casco-mtb|casco-ciclismo|bicicletta-|bici-)", item_slug):
                return "cycling"
            if re.match(r"^(orologio-multifunzione|smartwatch|sportwatch|gps-)", item_slug):
                return "gps_watch"
            if re.match(r"^(barretta-|gel-energetico|integratore-|proteine-)", item_slug):
                return "nutrition"
            if re.match(r"^(borraccia-|flask-|thermos-)", item_slug):
                return "hydration"

        # 3. Descriptive product URL slugs (Top4Running, MaxiSport, MisterRunning, Shopify stores, etc.)
        slug_m = (
            re.search(r"top4running\.it/p/([a-z0-9\-_]+)", u)
            or re.search(r"(?:maxisport\.com|deporvillage\.it)/([a-z0-9\-_]+)", u)
            or re.search(r"(?:misterrunning\.com|mistertennis\.com|nencinisport\.it)/it/([a-z0-9\-_]+)", u)
            or re.search(r"oliunid\.it/([a-z0-9\-_]+)", u)
            or re.search(r"/products/([a-z0-9\-_]+)", u)
        )
        if slug_m:
            slug = slug_m.group(1)
            if re.search(r"(?:^|[\-_])(?:running[\-_]shoe|trail[\-_]shoe|sneakers?|trainers?|bw[\-_]army|scarpe[\-_]da[\-_](?:running|corsa|trail|padel|tennis|basket|trekking|arrampicata)|scarpe[\-_]running|scarp[ae][\-_](?:padel|tennis|running|trail|uomo|donna|lifestyle)|scarpette[\-_]arrampicata|scarponi[\-_]trekking|ciabatte|sandal[oi]|mules?|clogs?|loafers?|mocassins?)(?:[\-_]|$)", slug):
                return "shoes"
            if re.search(r"(?:^|[\-_])(?:football[\-_]boot|scarpe[\-_]calcio|scarpini)(?:[\-_]|$)", slug):
                return "football_boots"
            if re.search(r"(?:^|[\-_])(?:socks?|calze|calzini)(?:[\-_]|$)", slug):
                return "socks"
            if re.search(r"(?:^|[\-_])(?:jacket|rain[\-_]jacket|windbreaker|vest|gilet|giacca|smanicato|anorak)(?:[\-_]|$)", slug):
                return "jacket"
            if re.search(r"(?:^|[\-_])(?:leggings?|tights?|tight[mw]|shorts?|pants|pantalone|pantaloni|pantaloncini|calzamaglia|jogger)(?:[\-_]|$)", slug):
                return "pants"
            if re.search(r"(?:^|[\-_])(?:t[\-_]?shirt|ls[\-_]tee|tee|tank|singlet|sweatshirt|hoodie|half[\-_]?zip|1[\-_]2[\-_]z|polo|bra|jsy|jersey|maglia|maglietta|felpa|canotta)(?:[\-_]|$)", slug):
                return "top"
            if re.search(r"(?:^|[\-_])(?:racchett[ae][\-_]padel)(?:[\-_]|$)", slug):
                return "racket"
            if re.search(r"(?:^|[\-_])(?:abbigliamento[\-_]snowboard|scarpon[ei][\-_]sci)(?:[\-_]|$)", slug):
                return "winter_sports"
            if re.search(r"(?:^|[\-_])(?:guanti)(?:[\-_]|$)", slug):
                return "gear"
            if re.search(r"(?:^|[\-_])(?:backpack|zaino|borraccia|flask|hydration)(?:[\-_]|$)", slug):
                return "hydration"
        return None

    @classmethod
    def _extract_url_garment_hint(cls, url: Optional[str]) -> Optional[str]:
        """Extract specific garment/item subtype from descriptive store URL slugs when title omits it."""
        if not url:
            return None
        u = url.strip().lower()
        slug_m = (
            re.search(r"top4running\.it/p/([a-z0-9\-_]+)", u)
            or re.search(r"cisalfasport\.it/it-it/[^/]+/([a-z0-9\-_]+)\.html", u)
            or re.search(r"/products/([a-z0-9\-_]+)", u)
            or re.search(r"(?:misterrunning\.com|nencinisport\.it)/it/([a-z0-9\-_]+)", u)
        )
        if not slug_m:
            return None
        slug = slug_m.group(1)
        for hint_label, pat in _URL_GARMENT_HINTS:
            if pat.search(slug):
                return hint_label
        return None

    @classmethod
    def _extract_url_fallback_key(cls, url: Optional[str], brand: Optional[str] = None) -> Optional[str]:
        """Derive a clean slug key from product URL when title cleaning yields no identifying model tokens."""
        if not url:
            return None
        u = url.strip().lower().split("?")[0].rstrip("/")
        path_parts = [seg for seg in u.split("/") if seg]
        if not path_parts:
            return None
        slug = path_parts[-1]
        if slug.endswith(".html") or slug.endswith(".htm"):
            slug = slug.rsplit(".", 1)[0]
        # Decathlon MP URLs end with a UUID; prefer the descriptive segment right before it
        if re.match(r"^[0-9a-f]{8}-[0-9a-f]{4}-", slug) and len(path_parts) >= 2:
            slug = path_parts[-2]
        raw_toks = re.split(r"[^a-z0-9]+", slug)
        brand_toks = set(re.findall(r"[a-z0-9]+", (brand or "").lower()))
        kept: List[str] = []
        for tok in raw_toks:
            if not tok or tok in _GENERIC_SLUG_NOISE or tok in brand_toks:
                continue
            # Skip store-specific SKU suffixes (e.g. 's5934311', '052654401', 'a000001036')
            if re.match(r"^(?:\d{5,}|s\d{6,}|a\d{6,}|p\d{5,})$", tok):
                continue
            if tok not in kept:
                kept.append(tok)
            if len(kept) >= 4:
                break
        return " ".join(kept) if kept else None

    @classmethod
    def extract_brand(cls, title: str, existing_brand: Optional[str] = None, url: Optional[str] = None) -> Optional[str]:
        """Detect standard canonical brand name from title, existing hint, or structured store URL."""
        lower_title = (title or "").lower()
        is_junk = cls.is_non_sport_junk(lower_title)

        # 0. Explicit multi-word brands that collide with running/watch brands ('Brooks England', 'Polar Skate Co', 'Fox Head')
        u_low = (url or "").lower()
        if "brooks england" in lower_title or "brooks-england" in u_low or ("brooks" in lower_title and re.search(r"\b(sella|saddle|b17|cambium|c17|c15)\b", lower_title)):
            return "Brooks England"
        if "polar skate" in lower_title or "polar-skate-co" in u_low:
            return "Polar Skate Co."
        if "fox head" in lower_title or re.search(r"\bfox\b.*\b(ranger|flexair|defend|proframe|speedframe|dropframe)\b", lower_title):
            return "Fox"

        # 1. Check non-ambiguous known brands in the main title (before colorway dash) first, earliest position wins
        main_part = _SPLIT_DASH_RE.split(lower_title)[0]
        best_match: Optional[Tuple[int, int, str]] = None
        for b, b_pat in _PRIMARY_BRAND_PATTERNS:
            m = b_pat.search(main_part)
            if m:
                cand = (m.start(), -len(b), b)
                if best_match is None or cand < best_match:
                    best_match = cand
        if best_match:
            b = best_match[2]
            return BRAND_ALIASES.get(b, b.title())

        for b, b_pat in _PRIMARY_BRAND_PATTERNS_DESC:
            if b_pat.search(lower_title):
                return BRAND_ALIASES.get(b, b.title())

        if _APPLE_WATCH_RE.search(lower_title):
            return "Apple"

        # 2. Check existing_brand if valid and not a store name or ambiguous false positive
        if existing_brand:
            eb_lower = existing_brand.strip().lower()
            if eb_lower not in STORE_NAMES_LOWER and eb_lower not in _AMBIGUOUS_BRANDS:
                if eb_lower in BRAND_ALIASES:
                    return BRAND_ALIASES[eb_lower]
                if eb_lower in _PRIMARY_BRANDS:
                    return BRAND_ALIASES.get(eb_lower, eb_lower.title())

        # 2b. Check structured partner URL brand BEFORE ambiguous iconic model guesses
        # (prevents Nike Pacer gloves -> Polar, Siux Fenix padel racket -> Garmin, Head Instinct tennis -> Garmin, Adidas Pacer shorts -> Polar!)
        url_brand = cls.extract_brand_from_url(url)
        if url_brand:
            return url_brand

        # 3. Check iconic model mapping (skip if item is motorcycle/marine/bike-headset junk)
        is_bike_headset = any(w in lower_title for w in ("sterzo", "chris king", "headset", "nothreadset", "griplock", "is42"))
        if not is_junk:
            is_birkenstock_clog = any(w in lower_title for w in ("birkenstock", "suede", "oiled", "eva", "ciabatt", "zoccol"))
            is_apparel_item = bool(_APPAREL_NO_SHOE_RE.search(lower_title))
            # Check sub-brand lines first so they take precedence over generic shoe words (e.g. 'acg ... challenger')
            for model_sub, brand_name, m_pat in _ICONIC_MODEL_PATTERNS:
                if model_sub not in _SUB_BRAND_MODEL_KEYS:
                    continue
                if m_pat.search(lower_title):
                    return brand_name
            for model_sub, brand_name, m_pat in _ICONIC_MODEL_PATTERNS:
                if model_sub in _SUB_BRAND_MODEL_KEYS:
                    continue
                if model_sub == "dropset" and is_bike_headset:
                    continue
                if model_sub == "boston" and is_birkenstock_clog:
                    continue
                if model_sub in _AMBIGUOUS_SHOE_MODEL_KEYS and is_apparel_item:
                    continue
                if model_sub == "fenix" and (
                    re.search(r"\b(ridley|joma|siux|komono|12k|3k|18k|carbon\s+javi|racchett|padel|flow|attacch|snowboard|bici|biciclett|barefoot)\b", lower_title)
                    or not re.search(r"\b(garmin|f[eē]nix\s*(?:[56789e]\b|solar|sapphire|pro|amoled|chronos|42\s*mm|43\s*mm|47\s*mm|51\s*mm))\b", lower_title)
                ):
                    continue
                if model_sub == "instinct" and (
                    re.search(r"\b(scarpa|vsr?|arrampicat|climbing|gilet|zaino|idratazion|coperta|sicurezza|eklipse|peruzzo|portabici|porte\s+velo|lucchetto|raquettes|ciaspole|tsl|muta|apnea|mares|neoprene|head|tennis|team\s*20\d\d|telaio|jordan|retro|tacchett|adizero)\b", lower_title)
                    or not re.search(r"\b(garmin|instinct\s*(?:[23e]\b|solar|crossover|tactical|40\s*mm|45\s*mm|50\s*mm))\b", lower_title)
                ):
                    continue
                if model_sub in ("vantage", "pacer", "ignite") and (
                    is_apparel_item
                    or re.search(r"\b(guant|gloves|mips|casco|helmet|smith|chaussure|scarp|shoe|sneaker|slide|ciabatt|racer|big3|361|under\s+armour|gobik|dotout|northwave|rh\+|craft|nike|adidas|lightweight|midweight|calzamaglia|select|fix|charged)\b", lower_title)
                    or not re.search(r"\b(polar|orologi|smartwatch|sportwatch|gps|watch|vantage\s*[mv]\d)\b", lower_title)
                ):
                    continue
                if model_sub in ("pace 3", "pace 4", "pace pro", "apex 2", "apex 4", "vertix") and re.search(r"\b(rollerblade|ruote|pattini|greys|reel|fishing|pesca|scarp|shoe)\b", lower_title):
                    continue
                if model_sub == "lebron" and re.search(r"\b(babolat|juan\s+lebron|padel|premura|veron|viper|trucker)\b", lower_title):
                    continue
                if model_sub == "hyperion" and re.search(r"\b(joola|pickleball|racchett)\b", lower_title):
                    continue
                if model_sub == "neo" and not re.search(r"\b(tacx|rull[oi]|trainer|smart\s*trainer)\b", lower_title):
                    continue
                if model_sub == "ride" and re.search(r"\b(bib|salopette|columbia|adventure\s+ride|ciclismo)\b", lower_title):
                    continue
                if model_sub == "nano" and re.search(r"\b(nano[\s-]?air|patagonia|freeride|giacca|jkt)\b", lower_title):
                    continue
                if model_sub == "flux" and not re.search(r"\b(tacx|rull[oi]|trainer|smart\s*trainer)\b", lower_title):
                    continue
                if model_sub == "edge" and not ("garmin" in lower_title or _EDGE_MODEL_RE.search(lower_title)):
                    continue
                if model_sub == "boston" and re.search(r"\b(celtics|nba|basketball)\b", lower_title):
                    continue
                if m_pat.search(lower_title):
                    return brand_name
        if "adizero" in lower_title:
            return "Adidas"

        # 4. Disambiguate ambiguous brand names ('scarpa', 'elite', 'on', 'head', 'polar')
        if _WORD_SCARPA_RE.search(lower_title):
            scarpa_models = {
                "ribelle", "mojito", "spin", "golden gate", "mescalito", "atom", "chimera",
                "drago", "phantom", "zen", "boostic", "instinct", "marmolada", "rapid", "rush",
                "kinesis", "maestrale", "alien"
            }
            if any(m in lower_title for m in scarpa_models) or any(
                w in lower_title for w in ("arrampicata", "alpinismo", "climbing", "scarpette", "scarponi")
            ):
                return "Scarpa"

        if _WORD_ELITE_RE.search(lower_title):
            elite_cycling_terms = {
                "rullo", "rulli", "trainer", "suito", "direto", "tuo", "qubo", "novo",
                "arion", "portaborraccia", "borraccia", "fly tex", "custom race", "sterzo"
            }
            if any(w in lower_title for w in elite_cycling_terms):
                return "Elite"

        if _WORD_ON_RE.search(lower_title):
            if lower_title.startswith("on ") or any(w in lower_title for w in ("cloud", "roger", "on running")):
                return "On"

        if _WORD_HEAD_RE.search(lower_title):
            if not any(w in lower_title for w in ("fox", "ranger", "flexair", "defend")) and any(
                w in lower_title for w in ("padel", "racchetta", "pala", "speed", "extreme", "delta", "gravity", "radical", "tennis", "sci", "scarpone")
            ):
                return "Head"

        if _WORD_POLAR_RE.search(lower_title):
            if not any(
                w in lower_title
                for w in (
                    "felpa", "pile", "giacca", "fleece", "lacoste", "columbia", "cardigan",
                    "scaldacollo", "casco", "kask", "poc", "roxy", "cappuccio", "rain",
                    "polar white", "cinghia", "guanti", "pantalon", "maglia", "shoecover",
                    "gobik", "dotout", "nocta", "acid", "chalet", "northwave", "skate",
                    "polarizzat", "berretto", "girocollo", "dave", "surf", "caged"
                )
            ):
                return "Polar"

        if existing_brand and existing_brand.strip().lower() not in STORE_NAMES_LOWER and existing_brand.strip().lower() != "elite":
            eb_low = existing_brand.strip().lower()
            eb_spaced = eb_low.replace("-", " ").replace("_", " ").strip()
            if eb_low in BRAND_ALIASES:
                return BRAND_ALIASES[eb_low]
            if eb_spaced in BRAND_ALIASES:
                return BRAND_ALIASES[eb_spaced]
            url_brand = cls.extract_brand_from_url(url)
            if url_brand:
                return url_brand
            return eb_spaced.title()
        url_brand = cls.extract_brand_from_url(url)
        if url_brand:
            return url_brand
        return None

    @classmethod
    def canonicalize_brand(cls, raw_brand: Optional[str], title: str = "", url: Optional[str] = None) -> Optional[str]:
        """Normalize merchant sub-brands and duplicate casings to canonical parent brand names."""
        raw = (raw_brand or "").strip()
        if raw:
            low = raw.lower()
            spaced = re.sub(r"[-_]+", " ", low).strip()
            spaced = re.sub(r"\s+", " ", spaced)
            if low in BRAND_ALIASES:
                return BRAND_ALIASES[low]
            if spaced in BRAND_ALIASES:
                return BRAND_ALIASES[spaced]
            if low not in STORE_NAMES_LOWER and low not in _AMBIGUOUS_BRANDS:
                # Handle prefix sub-brands not explicitly enumerated (e.g. "adidas Originals ...", "ASICS ...")
                for sub_prefix, canonical in (
                    ("adidas ", "Adidas"),
                    ("asics ", "Asics"),
                    ("nike ", "Nike"),
                    ("puma ", "Puma"),
                    ("mm6 maison margiela", "Maison Margiela"),
                    ("maison margiela", "Maison Margiela"),
                ):
                    if spaced.startswith(sub_prefix):
                        return canonical
                extracted = cls.extract_brand(title, existing_brand=raw, url=url)
                if extracted:
                    return BRAND_ALIASES.get(extracted.lower(), extracted)
                return raw
        return cls.extract_brand(title, existing_brand=raw or None, url=url)

    @classmethod
    def _has_eu_shoe_sizes(cls, available_sizes: Optional[List[str]]) -> int:
        if not available_sizes:
            return 0
        eu_re = re.compile(r"^(?:eu\s*)?(3[5-9]|4[0-9])(?:[.,]5|\s+[12]/3|[.,]33|[.,]67)?$", re.IGNORECASE)
        hits = 0
        for sz in available_sizes:
            s = str(sz or "").strip()
            if eu_re.match(s):
                hits += 1
        return hits

    @classmethod
    def detect_article_type(cls, title: str, url: Optional[str] = None, available_sizes: Optional[List[str]] = None) -> str:
        """Categorize item into article type (e.g. case, strap, pack, jacket, pants, top, swim, football_boots, shoes, gps_watch, gear, non_sport)."""
        tl = (title or "").lower()
        if cls.is_non_sport_junk(tl):
            return "non_sport"
        result = cls._detect_article_type_core(title, url=url)
        if result in ("racket", "tennis") and available_sizes:
            if cls._has_eu_shoe_sizes(available_sizes) >= 2 and not re.search(r"\b(racchett[ae]|pala\b|telaio)\b", tl):
                return "shoes"
        if result == "gear" and available_sizes:
            eu_hits = cls._has_eu_shoe_sizes(available_sizes)
            non_shoe_guard = re.search(
                r"\b(pant|pants|pantalon|short|shorts|tight|tights|legging|jeans|t[\s-]*shirt|maglia|maglietta|felpa|hoodie|giacca|jacket|coat|vest|gilet|casco|helmet|bici|bike|biciclett|telaio|frame|sci|ski|snowboard|scarpon[ei]\s+da\s+sci|attacch|guant|glove|calz[ae]|calzin|sock|zaino|backpack|borsa|bag|racchett|racket|pala|occhial|sunglass|goggle|orolog|watch|cinturin|strap|manubri|sella|coperton|pneumatic|ruot[ae]|pedal|portabic|rull[oi]|trainer\s+interattivo|muta|costume|pinne|maschera|berretto|cappello|cap|beanie|sciarpa|fascia\s+cardio|hrm|sensore|ciabatt[ae]|slides?|infradito|flip[\s-]*flops?|sandal[oi]|pantofol[ae]|zoccol[oi]|clogs?|adilette|pool|benassi|victori)\b",
                tl,
            )
            if not non_shoe_guard:
                shoe_cue = re.search(r"\b(sneaker|trainer|shoe|shoes|scarpa|scarpe|slipper|mocassin|loafer|clog|mule|bw\s*army|samba|gazelle|spezial|dunk|campus|forum|joker|biospeed|ag\s*[56]|centauri|high|low|mid)\b", tl)
                if eu_hits >= 2 or (eu_hits >= 1 and shoe_cue):
                    return "shoes"
        return result

    @classmethod
    def _detect_article_type_core(cls, title: str, url: Optional[str] = None) -> str:
        tl = (title or "").lower()
        url_low = (url or "").lower()
        # Strip trailing colorway suffix (e.g. '- Summit White/black/phantom') when checking colorway-sensitive patterns
        parts = _SPLIT_DASH_RE.split(tl)
        tl_main = tl
        if len(parts) > 1:
            is_sku_prefix = bool(_SKU_CODE_RE.search(parts[0]))
            is_store_prefix = any(s in parts[0] for s in ("decathlon", "cisalfa", "maxisport", "nencini", "top4running", "misterrunning"))
            tokens_0 = set(_ALNUM_WORD_RE.findall(parts[0]))
            if not is_sku_prefix and not is_store_prefix and not tokens_0.issubset(_GENERIC_TITLE_WORDS):
                tl_main = parts[0]

        for atype, patterns in _COMPILED_ARTICLE_PATTERNS:
            if atype == "case":
                if re.search(r"\b(giacc[ae]|felp[ae]|hoodie|pantalon|shorts?|leggings?|tights?|magli[ae]|t-?shirts?|scarp[ae]|shoes?)\b", tl_main) and not re.search(r"\b(custodi[ae]|pellicol[ae]|vetro\s*temp|salvaschermo|protezion[ei]\s+(?:lo\s+)?schermo|cavo)\b", tl_main):
                    continue
            elif atype == "mount":
                if re.search(r"\b(reggisen[oi]|bra\b|leggings?|tights?|pantalon|shorts?|magli[ae]|t-?shirts?|scarp[ae]|shoes?)\b", tl_main) and not re.search(r"\b(portaborracc|manubrio|bici|bike|garmin|bryton|wahoo|smartphone)\b", tl_main):
                    continue
            elif atype == "strap":
                if re.search(r"\b(bikini|costum[ei]|sneakers?|scarp[ae]|shoes?|sandal[oi]|ciabatt[ae]|reggisen[oi]|bra\b)\b", tl_main) and not re.search(r"\b(cinturin[oi]|watch|orologi|garmin|coros|polar|suunto|quickfit|\d{2}\s*mm)\b", tl_main):
                    continue
                if re.search(r"\b(heart\s+rate|hrm|cardio|cardiofrequenz|tickr|trackr|h10|h9|h303|h603|h613|h803|hr50|shrm|beat)\b", tl) and not re.search(r"\b(ricambi[oi]|sottopancia|cinturin[oi]|replacement)\b", tl):
                    continue
            elif atype == "pack":
                if re.search(r"\b(scarp[ae]|shoes?|sneakers?|calcio|calcetto|predator|copa\s+(?:pure|sense|gloro)|mercurial|tiempo|phantom|f50|furon|future\s*[78]|ultra\s*5|pegasus|vaporfly|alphafly|nimbus|clifton|bondi|adizero|fg|ag|tf|mg|sg)\b", tl_main):
                    continue
            elif atype == "gps_watch":
                if re.search(r"\b(cavo|caricatore|caricabatteri|ricarica|usb|adattatore|accessorio\s+orologio|cinturin|cinghia|quickfit|portabici|porte\s+velo|racchett[ae]|padel|12k|3k|18k|siux|komono|casio|g[\s-]*shock|gma[\s-]|nixon|anello|helio\s+ring|smart\s*ring|attacch[oi]|snowboard|raquettes|ciaspole|muta|apnea|gilet|zaino|idratazion|coperta|sicurezza|eklipse|ridley|biciclett|bici|joma\s+fenix|scarpe|scarpette|chaussure|shoe|sneaker|barefoot|instinct\s+vsr?|head|telaio|jordan|retro|tacchett|mips|casco|helmet|smith|rollerblade|ruote|reel|fishing|pesca|varia\s+radar|etrex|gpsmap|map\s+h1|coros\s+beat|big3|ignite\s+(?:pro|select)|racer\s+pacer|ahead\s+clock|by\.?schulz|flow\s+link|shokz|openrun|openswim|openfit|opendots|suunto\s+(?:wing|sonic|spark)|bussola|mc[\s-]?2|mb[\s-]?6|bilancia|body\s+scan|index\s+s2|elettrostimolator|compex|lampada\s+frontale|fascia\s+cardio|sensore\s+di\s+frequenza|sottopancia)\b", tl):
                    continue
            elif atype == "racket":
                if not re.search(r"\b(racchett[ae]|pala\s*padel)\b", tl_main):
                    if re.search(r"\b(scarp[ae]|shoes?|sneakers?|shorts?|pantaloncin[oi]|pantalon[ie]|magli[ae]|t-?shirts?|giacc[ae]|calz[ae]|cappellin[oi]|trucker|premura|weightlifting|gtx|gore[\s-]*tex)\b", tl_main):
                        continue
                    if re.search(r"(?:^|[\-_/])(?:scarp[ae]|shoes?|sneakers?|pantaloncin[oi]|shorts?|magli[ae]|t-?shirt|felp[ae]|giacc[ae]|calz[ae]|bors[ae]|zain[oi]|paletero|pallin[ae]|overgrip|grip)(?:[\-_/.]|$)", url_low):
                        continue
                    if re.search(r"\b(?:crazyquick|game\s+ff|gel[\s-]*(?:dedicate|challenger|resolution|game)|express\s+light|jet\s+(?:mach|viva|premura)|solution\s+speed|rush\s+pro|movea|kaos|motion\s+pro|revolt\s+pro|sprint\s+pro|vapor\s+pro|court\s*ff)\b", tl_main):
                        continue
            elif atype == "tennis":
                if not re.search(r"\b(racchett[ae]|telaio)\b", tl_main) and re.search(
                    r"(?:^|[\-_/])(?:scarp[ae]|shoes?|sneakers?|pantaloncin[oi]|shorts?|magli[ae]|t-?shirt|felp[ae]|giacc[ae]|calz[ae]|bors[ae]|zain[oi]|pallin[ae]|overgrip|cord[ae]|matass|antivibr)(?:[\-_/.]|$)",
                    url_low,
                ):
                    continue
            elif atype == "football_boots":
                if _NON_FOOTBALL_CUE_RE.search(tl_main) and not _FOOTBALL_EXPLICIT_RE.search(tl_main):
                    continue
                for pattern in patterns:
                    if pattern.search(tl_main):
                        return atype
                continue
            for pattern in patterns:
                if pattern.search(tl):
                    return atype
        # Check structured store URLs (e.g. Cisalfa / Alltricks / MaxiSport) BEFORE ambiguous iconic model guesses!
        url_cat = cls.detect_category_from_url(url)
        if url_cat:
            return url_cat

        # Check if it matches any iconic shoe/watch model before defaulting
        is_apparel_item = bool(_APPAREL_NO_SHOE_RE.search(tl))
        for model_sub, brand_name, m_pat in _ICONIC_MODEL_PATTERNS:
            if m_pat.search(tl_main):
                if brand_name in ("Garmin", "Polar", "Coros", "Suunto"):
                    if model_sub in ("hrm 200", "hrm 600", "hrm-pro", "hrm-pro plus", "hrm-dual", "hrm dual", "hrm-fit", "hrm fit", "hrm-swim", "hrm swim", "verity sense", "polar h10", "polar h9", "coros pod", "coros beat", "running dynamics pod"):
                        return "sensor"
                    if model_sub in ("edge", "coros dura", "varia"):
                        if model_sub != "edge" or "garmin" in tl or _EDGE_MODEL_RE.search(tl):
                            return "cycling"
                        continue
                    if model_sub in ("suunto wing", "suunto sonic"):
                        return "gear"
                    if model_sub == "fenix":
                        if re.search(r"\b(ridley|joma|siux|komono|12k|3k|18k|racchett|padel|flow|attacch|snowboard|bici|barefoot)\b", tl):
                            continue
                        if not re.search(r"\b(garmin|f[eē]nix\s*(?:[56789e]\b|solar|sapphire|pro|amoled|chronos|42\s*mm|43\s*mm|47\s*mm|51\s*mm))\b", tl):
                            continue
                    if model_sub == "instinct":
                        if re.search(r"\b(scarpa|vsr?|arrampicat|climbing|gilet|zaino|idratazion|coperta|sicurezza|eklipse|peruzzo|portabici|porte\s+velo|raquettes|ciaspole|tsl|muta|apnea|mares|neoprene|head|tennis|team\s*20\d\d|telaio|jordan|retro|tacchett)\b", tl):
                            continue
                        if not re.search(r"\b(garmin|instinct\s*(?:[23e]\b|solar|crossover|tactical|40\s*mm|45\s*mm|50\s*mm))\b", tl):
                            continue
                    if model_sub in ("pacer", "vantage", "ignite"):
                        if is_apparel_item or re.search(r"\b(craft|guant|gloves|mips|casco|helmet|smith|chaussure|scarp|shoe|sneaker|slide|ciabatt|racer|big3|361|under\s+armour|gobik|dotout|northwave|rh\+|nike|adidas|lightweight|midweight|select|fix|charged)\b", tl):
                            continue
                        if not re.search(r"\b(polar|orologi|smartwatch|sportwatch|gps|watch|vantage\s*[mv]\d)\b", tl):
                            continue
                    if model_sub in ("pace 3", "pace 4", "pace pro", "apex 2", "apex 4", "vertix"):
                        if re.search(r"\b(rollerblade|ruote|pattini|greys|reel|fishing|pesca|scarp|shoe)\b", tl):
                            continue
                    return "gps_watch"
                if brand_name in ("Oakley",):
                    return "eyewear"
                if brand_name in ("Shokz", "Compex"):
                    return "gear"
                if brand_name == "Bullpadel":
                    if "bullpadel" in tl or "padel" in tl or "pala" in tl or "racchett" in tl:
                        return "racket"
                    continue
                if brand_name in ("Babolat", "Wilson", "Yonex") and model_sub in ("pure drive", "pure aero", "pure strike", "pro staff", "ezone", "vcore", "percept"):
                    return "tennis"
                if model_sub in ("lebron", "giannis", "sabrina", "luka", "tatum", "harden", "curry", "way of wade"):
                    if model_sub == "lebron" and re.search(r"\b(babolat|juan\s+lebron|padel|premura|veron|viper|trucker)\b", tl):
                        continue
                    return "basketball"
                if model_sub in ("hawx", "redster", "speedmachine", "promachine"):
                    return "winter_sports"
                if brand_name in ("Wahoo", "Tacx"):
                    if (brand_name.lower() in tl or "trainer" in tl or "rullo" in tl or "rulli" in tl) and not re.search(r"\b(tappetino|mat|corpetto|cassette|haylou|watch|smartwatch)\b", tl):
                        return "trainer"
                    continue
                if model_sub in _SUB_BRAND_MODEL_KEYS or (model_sub in _AMBIGUOUS_SHOE_MODEL_KEYS and is_apparel_item):
                    continue
                return "shoes"
        # Do NOT blindly dump unknown items (neckwear, bike parts, accessories) into 'shoes'
        if _FALLBACK_SHOE_HINT_RE.search(tl):
            return "shoes"
        return "gear"

    @classmethod
    def clean_title(cls, title: str, brand: Optional[str] = None) -> Tuple[str, Optional[str]]:
        """Splits off colorway/descriptions and strips noise words while preserving model version and garment type."""
        # Normalize special watch diacritics (e.g. 'Fēnix' -> 'Fenix', 'vívoactive' -> 'vivoactive') so ILIKE search always matches
        norm_title = (
            (title or "")
            .replace("ē", "e").replace("Ē", "E")
            .replace("í", "i").replace("Í", "I")
            .replace("connectée", "connectee").replace("Connectée", "Connectee")
        )
        # Normalize fractions like 1/2 zip and 1/4 zip before splitting on slashes/punctuation
        norm_title = _HALF_ZIP_RE.sub("half zip", norm_title)
        norm_title = _QUARTER_ZIP_RE.sub("quarter zip", norm_title)
        norm_title = _LONG_SLEEVE_RE.sub("manica lunga", norm_title)
        norm_title = _SHORT_SLEEVE_RE.sub("manica corta", norm_title)

        # Split on dash or pipe that separates model from color description or category breadcrumb
        parts = _SPLIT_DASH_RE.split(norm_title)
        base = parts[0]
        colorway = parts[-1].strip() if len(parts) > 1 else None

        # Check if parts[0] is an internal SKU/MPN code (e.g. Decathlon "NIKE FQ0912-400 — Scarpe da running uomo Nike Pegasus 41"),
        # a store name, or a generic brand/category prefix (e.g. "SCOTT Scarpe - Trail - Uomo - Supertrac 3 - Arancione")
        if len(parts) > 1:
            is_sku_code = bool(_SKU_CODE_RE.search(parts[0]))
            is_store_name = any(s in parts[0].lower() for s in ("decathlon", "cisalfa", "maxisport", "nencini", "top4running", "misterrunning"))
            tokens_0 = set(_ALNUM_WORD_RE.findall(parts[0].lower()))
            brand_tokens = set(_ALNUM_WORD_RE.findall(brand.lower())) if brand else set()
            non_brand_tokens_0 = tokens_0 - brand_tokens
            if is_sku_code or is_store_name or not non_brand_tokens_0 or non_brand_tokens_0.issubset(_GENERIC_TITLE_WORDS):
                best_part = None
                fallback_part = None
                for p in parts[1:]:
                    p_toks = set(_ALNUM_WORD_RE.findall(p.lower())) - brand_tokens
                    non_stop = p_toks - STOPWORDS
                    if non_stop:
                        if _DIGIT_RE.search(p) or any(k in p.lower() for k in ICONIC_MODEL_BRANDS):
                            best_part = p
                            break
                        elif not non_stop.issubset(_GENERIC_TITLE_WORDS | {"impermeabili", "impermeabile", "leggere", "ammortizzate", "strada"}):
                            if best_part is None:
                                best_part = p
                        elif fallback_part is None:
                            fallback_part = p
                chosen = best_part or fallback_part
                if chosen:
                    base = chosen
                    colorway = parts[-1].strip() if chosen != parts[-1] else parts[0].strip()

        text = base.lower()
        # Strip explicit EU/US/UK/variant sizes BEFORE punctuation splitting turns '41 1/3' into '41 1 3'
        text = re.sub(
            r"\(\s*(?:(?:size|taglia|tg\.?|gr\.?|größe|eu|us|uk)\s*[:\-]?\s*)?(?:3[5-9]|4[0-9])(?:\s*[12]\s*/\s*3|[.,]\d+)?\s*\)",
            " ",
            text,
            flags=re.IGNORECASE,
        )
        text = re.sub(
            r"\b(?:size|taglia|tg\.?|gr\.?|größe)\s*[:\-]?\s*(?:(?:eu|us|uk)\s*)?(?:3[5-9]|4[0-9])(?:\s*[12]\s*/\s*3|[.,]\d+)?\b",
            " ",
            text,
            flags=re.IGNORECASE,
        )
        text = re.sub(
            r"\b(?:size|taglia|tg\.?|gr\.?|größe)\s*[:\-]?\s*(?:[234]?x{1,3}[sml]|[sml])\b",
            " ",
            text,
            flags=re.IGNORECASE,
        )
        text = re.sub(r"\b(?:3[5-9]|4[0-9])\s+[12]\s*/\s*3\b", " ", text)
        text = re.sub(r"\b(?:eu|us|uk)\s*(?:3[5-9]|4[0-9])(?:\s*[12]\s*/\s*3|[.,]\d+)?\b", " ", text, flags=re.IGNORECASE)
        text = _PARENS_RE.sub(" ", text)
        # Preserve x-bionic and gt-2000 compounds before stripping punctuation
        text = _XBIONIC_RE.sub("xbionic", text)
        text = _TREX_RE.sub("trex", text)
        text = _TSHIRT_RE.sub("tshirt", text)
        text = _PUNCT_RE.sub(" ", text)
        text = re.sub(r"\bhoka\s+one(?:\s+one)?\b", "hoka", text)
        text = re.sub(
            r"(\d)(black|white|blue|blu|nero|bianco|rosso|red|green|verde|grey|gray|orange|pink|yellow|silver)\b",
            r"\1 \2",
            text,
        )

        # Remove all occurrences of the brand
        if brand:
            b_low = brand.lower()
            text = re.sub(rf"\b{re.escape(b_low)}\b", " ", text)
            if b_low == "x-bionic":
                text = text.replace("xbionic", " ")
            elif b_low == "under armour":
                text = re.sub(r"\bua\b", " ", text)
            for p in b_low.split():
                if len(p) > 2:
                    text = re.sub(rf"\b{re.escape(p)}\b", " ", text)

        # Standardize known compounds & strip noisy descriptors
        text = _GARA_STRADA_RE.sub(" ", text)
        text = _TWO_IN_ONE_RE.sub("2in1", text)
        text = _OPT_ZOOM_MODEL_RE.sub(r"\1", text)
        text = _GORETEX_RE.sub("gtx", text)
        text = _SUPERCOMP_RE.sub("supercomp", text)
        text = _NUM_VERSION_JOIN_RE.sub(r"\1 \2", text)

        # Strip tech fabrics ONLY when other identifying model tokens remain (prevents 'Under Armour ColdGear' -> '')
        text_no_tf = text
        for tf_pat in _TECH_FABRIC_PATTERNS:
            text_no_tf = tf_pat.sub(" ", text_no_tf)
        remaining_after_tf = [
            t for t in text_no_tf.split()
            if t not in STOPWORDS and not _LONG_DIGITS_RE.match(t) and t != "s"
        ]
        if remaining_after_tf:
            text = text_no_tf

        tokens = text.split()
        cleaned_tokens = []
        for idx, t in enumerate(tokens):
            if t in STOPWORDS or _LONG_DIGITS_RE.match(t) or t == "s":
                continue
            # Drop connector 'x' in "Puma x Hyrox"
            if t == "x" and idx + 1 < len(tokens) and tokens[idx + 1] == "hyrox":
                continue
            cleaned_tokens.append(t)

        # Deduplicate repeated tokens (both consecutive and non-consecutive) while preserving order
        dedup_tokens = []
        seen_tokens = set()
        for t in cleaned_tokens:
            if len(t) >= 2 and t in seen_tokens:
                continue
            if not dedup_tokens or dedup_tokens[-1] != t:
                dedup_tokens.append(t)
                if len(t) >= 2:
                    seen_tokens.add(t)

        return " ".join(dedup_tokens).strip(), colorway

    @classmethod
    def build_canonical_display_name(cls, title: str, brand: Optional[str] = None, url: Optional[str] = None) -> str:
        """Build a clean, complete, human-readable canonical product title from an offer title."""
        eff_brand = cls.extract_brand(title, brand, url=url)
        cleaned_base, _ = cls.clean_title(title, eff_brand)
        if not cleaned_base:
            cleaned_base = re.sub(r"\s+", " ", (title or "").strip())
        canonical = f"{eff_brand} {cleaned_base.title()}" if eff_brand and eff_brand.lower() not in cleaned_base.lower() else cleaned_base.title()
        if eff_brand:
            canonical = re.sub(r"^(" + re.escape(eff_brand) + r"\s+)+", f"{eff_brand} ", canonical, flags=re.IGNORECASE).strip()
        return canonical

    @classmethod
    def extract_cluster_key(cls, offer: Offer) -> str:
        """
        Generates a strictly partitioned cluster key:
        Prevents cases/straps/packs from sharing keys with core devices or shoes,
        and retains exact model generation numbers (e.g. 965, 55, 41, Pro 5, v14, Hyrox).
        If a clean barcode/GTIN is present, ensures 100% deterministic grouping.
        """
        if offer.barcode and len(offer.barcode.strip()) >= 8:
            return f"barcode:{offer.barcode.strip()}"

        brand = cls.extract_brand(offer.title, offer.brand, url=offer.url) or "Generic"
        gender = cls.extract_gender(offer.title, offer.url)
        art_type = cls.detect_article_type(offer.title, url=offer.url, available_sizes=offer.available_sizes)
        url_lower = (offer.url or "").lower()
        if art_type != "case" and any(k in url_lower for k in ("copertura", "custodia", "silicone-case", "pellicola")):
            art_type = "case"
        cleaned_base, _ = cls.clean_title(offer.title, brand)

        tokens = cleaned_base.split()
        if art_type == "gps_watch":
            watch_noise = {
                "montre", "connectee", "connecte", "connesso", "connessa", "intelligente",
                "smart", "activity", "tracker", "triathlon", "sport", "gps",
                "orologio", "smartwatch", "sportwatch", "multifunzione", "multisport",
            }
            filtered_watch = [t for t in tokens if t not in watch_noise]
            if filtered_watch:
                tokens = filtered_watch
        elif art_type == "sensor":
            sensor_noise = {
                "fascia", "cardio", "cardiofrequenzimetro", "misuratore", "sensore",
                "frequenza", "cardiaca", "monitor", "heart", "rate", "bracciale",
                "cintura", "toracica", "ottico", "ottica", "bluetooth", "ant", "ble",
                "belt", "chest", "strap", "da", "braccio", "con", "di", "della",
                "tracker", "xs", "xl", "ml", "m", "l", "s",
            }
            filtered_sensor = [t for t in tokens if t not in sensor_noise]
            tokens = filtered_sensor if filtered_sensor else ["hrm"]
        model_parts: List[str] = []
        specific_count = 0
        i = 0

        important_qualifiers = {
            "pro", "music", "elite", "plus", "s", "x", "max", "tr", "atr", "gtx", "wp", "trail",
            "wide", "hyrox", "solar", "amp", "se", "power", "pwr", "warm", "winter",
        }

        while i < len(tokens):
            t = tokens[i]
            if t == "hyrox":
                i += 1
                continue
            model_parts.append(t)
            if t not in _CLUSTER_GENERIC_PREFIX_WORDS:
                specific_count += 1
            # Only treat digits, v+digits, or multi-char Roman numerals (ii, iii, iv, vi...) as version numbers
            # NEVER treat single 'x', 'i', 'v' as Roman numerals (fixes 'Puma x Hyrox', 'X-Bionic', etc.)
            is_num = bool(re.search(r"\d", t) or re.match(r"^(v\d+|ii|iii|iv|vi|vii|viii|ix|xi|xii|xiii|xiv|xv)$", t))
            if is_num:
                # Preserve second-stage generation numbers on known numeric shoe series
                # (e.g. 'gt 2000 14' vs 'gt 2000 15', 'gt 1000 14/15', '1080 v15', '880 v13/v15', 'xa pro 3d v9')
                if art_type == "shoes" and i + 1 < len(tokens):
                    nxt_num = tokens[i + 1]
                    if (_MULTI_NUM_SHOE_BASE_RE.match(t) and _SECOND_GEN_NUM_RE.match(nxt_num)) or _V_GEN_RE.match(nxt_num):
                        model_parts.append(nxt_num)
                        i += 1
                # Retain model qualifiers following the version number (e.g. 'deviate nitro 4 hyrox', 'adios pro 4', 'gt 2000 14 tr')
                while i + 1 < len(tokens) and tokens[i + 1] in important_qualifiers:
                    if tokens[i + 1] != "hyrox":
                        model_parts.append(tokens[i + 1])
                    i += 1
                break
            elif t in ("pro", "elite", "prime", "relief") and i + 1 < len(tokens):
                nxt = tokens[i + 1]
                if re.search(r"\d", nxt) or nxt in ("plus", "max", "ultra", "v6", "v5", "v4", "trail", "hyrox"):
                    if nxt != "hyrox":
                        model_parts.append(nxt)
                    i += 1
                    break
            elif specific_count >= 4:
                rem_tokens = tokens[i + 1:]
                skip_until = -1
                for r_idx, rem_t in enumerate(rem_tokens):
                    if r_idx <= skip_until:
                        continue
                    # Skip EU shoe size + fractional remnants (e.g. '41', '1', '3' or '36', '2', '3')
                    if re.match(r"^(?:3[5-9]|4[0-9])$", rem_t):
                        if r_idx + 2 < len(rem_tokens) and rem_tokens[r_idx + 1] in ("1", "2") and rem_tokens[r_idx + 2] == "3":
                            skip_until = r_idx + 2
                            continue
                        if art_type == "shoes":
                            continue
                    if (rem_t in ("gtx", "wp", "lunga", "corta", "sleeve", "warm", "merino", "zip") or bool(re.search(r"\d", rem_t))) and rem_t not in model_parts:
                        model_parts.append(rem_t)
                break
            i += 1

        if "hyrox" in tokens and "hyrox" not in model_parts:
            model_parts.append("hyrox")

        # Preserve structural footwear variants even when separated by extra words in the title
        token_set = set(tokens)
        full_title_low = (offer.title or "").lower()
        if art_type in ("shoes", "football_boots"):
            if ("gtx" in token_set or _GORETEX_RE.search(full_title_low)) and "gtx" not in model_parts:
                model_parts.append("gtx")
            elif (
                ("wp" in token_set or "waterproof" in token_set or "impermeabile" in token_set or "impermeabili" in token_set)
                and "gtx" not in model_parts
                and "wp" not in model_parts
                and "waterproof" not in model_parts
                and "impermeabile" not in model_parts
                and "impermeabili" not in model_parts
            ):
                model_parts.append("wp")
            if ("wide" in token_set or "2e" in token_set or "4e" in token_set) and "wide" not in model_parts:
                model_parts.append("wide")
            if "tr" in token_set and "tr" not in model_parts:
                model_parts.append("tr")
            if "atr" in token_set and "atr" not in model_parts:
                model_parts.append("atr")
            # Preserve cut (low/mid/high) on lifestyle/basketball silhouettes like Jordan 1, Air Force 1, Dunk
            if any(k in model_parts for k in ("force", "dunk")) or (brand.lower() == "jordan" and "1" in model_parts):
                for cut in _SHOE_CUT_TOKENS:
                    if cut in token_set and cut not in model_parts:
                        model_parts.append(cut)
                        break

        if art_type == "football_boots":
            existing_tier = any(tr in model_parts for tr in _FOOTBALL_TIER_TOKENS)
            if not existing_tier:
                # Ignore 'pro' in soleplate combos like 'SG-Pro' / 'FG-Pro'
                non_sole_pro = bool(re.search(r"(?<!sg[\s\-])(?<!fg[\s\-])(?<!ag[\s\-])\bpro\b", full_title_low))
                for tier in _FOOTBALL_TIER_TOKENS:
                    if tier == "pro" and not non_sole_pro:
                        continue
                    if tier in token_set:
                        model_parts.append(tier)
                        break
            if "laceless" in token_set and "laceless" not in model_parts:
                model_parts.append("laceless")
            for sole in _FOOTBALL_SOLE_TOKENS:
                if sole in token_set and sole not in model_parts:
                    model_parts.append(sole)
                    break

        # Disambiguate collection-only apparel/gear titles using URL garment subtype when title omits garment noun
        # (e.g. Top4Running "adidas BMW Berlin Marathon 2026" -> socks vs tank vs t-shirt vs cap vs tights)
        if art_type in ("top", "jacket", "pants", "socks", "gear", "hydration", "pack"):
            if not (set(model_parts) & _GARMENT_NOUN_TOKENS):
                url_hint = cls._extract_url_garment_hint(offer.url)
                if url_hint and url_hint not in model_parts:
                    model_parts.append(url_hint)

        if model_parts:
            model_key = " ".join(model_parts).strip()
        else:
            url_fallback = cls._extract_url_fallback_key(offer.url, brand=brand)
            model_key = url_fallback if url_fallback else "general"

        # Devices, electronics, eyewear, cycling trainers, rackets & gear are genderless
        if art_type in ("gps_watch", "cycling", "gear", "eyewear", "racket", "trainer", "sensor", "mount", "case", "strap", "pack", "nutrition", "hydration"):
            return f"{brand.lower()} {model_key} [{art_type}]"

        # Racing super-shoes (e.g. adios pro, alphafly, vaporfly, metaspeed, cielo, vanish, endorphin elite, sc elite)
        # are inherently unisex models with identical specs across genders
        is_racing_super_shoe = any(
            rw in model_key.lower() for rw in ("adios pro", "alphafly", "vaporfly", "metaspeed", "cielo", "vanish", "endorphin elite", "sc elite")
        )
        if is_racing_super_shoe:
            return f"{brand.lower()} {model_key} [{art_type}]"

        # Standard adult shoes: bridge 'Unisex' and 'Uomo' into standard adult cluster
        # (while preserving distinct 'Donna' and 'Junior' if women/kids specific)
        cluster_gender = gender
        if cluster_gender in ("Unisex", "Uomo"):
            cluster_gender = "Adult"

        return f"{brand.lower()} {model_key} [{art_type}] [{cluster_gender}]"

    @classmethod
    def partition_by_price_sanity(cls, cluster_offers: List[Offer]) -> List[List[Offer]]:
        """
        Detects extreme pricing anomalies (e.g. an €18 case mixed with €230 GPS)
        and isolates outliers into their own separate comparison cards.
        """
        if len(cluster_offers) <= 1:
            return [cluster_offers]

        sorted_offers = sorted(cluster_offers, key=lambda o: o.price)
        prices = [o.price for o in sorted_offers if o.price and o.price > 0]
        if not prices:
            return [sorted_offers]

        median_price = prices[len(prices) // 2]
        if median_price <= 0:
            return [sorted_offers]

        main_group: List[Offer] = []
        outliers: List[Offer] = []

        for o in sorted_offers:
            if not o.price:
                continue
            ratio = o.price / median_price
            # If an offer is less than 38% or more than 260% of the median, treat as outlier
            if ratio < 0.38 or ratio > 2.60:
                outliers.append(o)
            else:
                main_group.append(o)

        partitions: List[List[Offer]] = []
        if main_group:
            partitions.append(main_group)
        for out in outliers:
            partitions.append([out])

        return partitions

    @classmethod
    def compute_consensus_canonical_name(
        cls,
        cluster_offers: List[Offer],
        brand: Optional[str] = None,
    ) -> str:
        """
        Derives a clean, colorway-free canonical product name from a cluster of offers using
        statistical token consensus (never picking the longest colorway-stuffed offer title!).
        """
        if not cluster_offers:
            return ""

        cleaned_candidates: List[str] = []
        distinct_token_sets: List[set] = []
        seen_title_sigs = set()

        for o in cluster_offers:
            cb, _ = cls.clean_title(o.title, brand)
            if cb:
                cleaned_candidates.append(cb)
            norm_t = re.sub(r"[^a-z0-9àèéìòùáéíóúöüäçñ]+", " ", (o.title or "").lower()).strip()
            if norm_t and norm_t not in seen_title_sigs:
                seen_title_sigs.add(norm_t)
                distinct_token_sets.append(set(norm_t.split()))

        if not cleaned_candidates:
            fallback = min(cluster_offers, key=lambda o: len(o.title or "")).title or ""
            cleaned_base = re.sub(r"\s+", " ", fallback.strip())
        elif len(distinct_token_sets) >= 3:
            total_distinct = len(distinct_token_sets)

            def token_ratio(tok: str) -> float:
                tl = tok.lower()
                return sum(1 for ts in distinct_token_sets if tl in ts) / total_distinct

            garment_core_re = re.compile(
                r"^(?:tshirt|shirt|shorts?|pantalon[ei]|pantaloncin[oi]|magli[ae]|magliett[ae]|giacc[ae]|jacket|felp[ae]|hoodie|scaldacollo|leggings?|tights?|calzamagli[ae]|calz[ae]|calzin[oi]|socks?|zain[oi]|backpack|borracc(?:ia|e)|racchett[ae]|occhial[ie]|occhialin[oi]|cappellin[oi]|cappell[oi]|reggisen[oi]|canott[ae]|singlet|guant[oi]|casco|ciabatt[ae]|sandal[oi]|gilet|vest|polo|fascia|cardio|hrm)$",
                re.IGNORECASE,
            )

            # Pick the candidate with the richest consensus prefix (tie-breaking toward shorter clean names)
            best_base = ""
            best_key = (-1, 9999, 9999)
            for cand in cleaned_candidates:
                words = cand.split()
                if not words:
                    continue
                cut = len(words)
                while cut > 2 and token_ratio(words[cut - 1]) < 0.35 and not garment_core_re.match(words[cut - 1]):
                    cut -= 1
                trimmed_words = words[:max(cut, min(2, len(words)))]
                core_hits = sum(1 for w in trimmed_words if token_ratio(w) >= 0.35)
                score_key = (core_hits, -len(trimmed_words), -len(" ".join(trimmed_words)))
                if score_key > best_key:
                    best_key = score_key
                    best_base = " ".join(trimmed_words)
            cleaned_base = best_base or cleaned_candidates[0]
        elif len(cleaned_candidates) >= 2:
            # 2 distinct offers: prefer shorter strict prefix when extra suffix has no version digit
            # (e.g. "superblast 3" beats "superblast 3 fosforescente", while "pegasus trail 4" beats "pegasus trail")
            unique_cands = list(dict.fromkeys(cleaned_candidates))
            unique_cands.sort(key=lambda s: (len(s.split()), len(s)))
            chosen = unique_cands[0]
            for other in unique_cands[1:]:
                if other.startswith(chosen + " "):
                    suffix = other[len(chosen) + 1:].strip()
                    if re.fullmatch(r"\d+(?:\.\d+)?|v\d+", suffix):
                        chosen = other
                elif chosen.startswith(other + " "):
                    continue
                elif len(chosen.split()) < 2 and len(other.split()) >= 2:
                    chosen = other
            cleaned_base = chosen
        else:
            cleaned_base = cleaned_candidates[0]

        canonical = (
            f"{brand} {cleaned_base.title()}"
            if brand and brand.lower() not in cleaned_base.lower()
            else cleaned_base.title()
        )
        if brand:
            canonical = re.sub(
                r"^(" + re.escape(brand) + r"\s+)+",
                f"{brand} ",
                canonical,
                flags=re.IGNORECASE,
            ).strip()
        return canonical

    @classmethod
    def group_offers(cls, offers: List[Offer]) -> List[MatchedProductGroup]:
        """Group offers from different stores into consolidated, verified matched product cards."""
        clusters: Dict[str, List[Offer]] = defaultdict(list)

        for offer in offers:
            key = cls.extract_cluster_key(offer)
            clusters[key].append(offer)

        groups: List[MatchedProductGroup] = []

        for key, raw_cluster_offers in clusters.items():
            # Apply price sanity guardrail to partition any accidental outliers
            partitions = cls.partition_by_price_sanity(raw_cluster_offers)

            for cluster_offers in partitions:
                if not cluster_offers:
                    continue

                brand_counts: Dict[str, int] = defaultdict(int)
                for o in cluster_offers:
                    b = cls.extract_brand(o.title, o.brand, url=o.url)
                    if b:
                        brand_counts[b] += 1
                brand = max(brand_counts.items(), key=lambda kv: kv[1])[0] if brand_counts else None
                sample_offer = min(cluster_offers, key=lambda o: len(o.title or ""))
                offer_genders = {cls.extract_gender(o.title, o.url) for o in cluster_offers}
                has_uomo = any(g in ("Uomo", "Uomo | Donna") for g in offer_genders)
                has_donna = any(g in ("Donna", "Uomo | Donna") for g in offer_genders)
                if has_uomo and has_donna:
                    gender = "Uomo | Donna"
                elif has_uomo:
                    gender = "Uomo"
                elif has_donna:
                    gender = "Donna"
                elif "Junior" in offer_genders:
                    gender = "Junior"
                else:
                    gender = "Unisex"
                art_type = cls.detect_article_type(sample_offer.title, url=sample_offer.url, available_sizes=sample_offer.available_sizes)

                # Consensus Canonical Name Generation (colorway-free by cluster token consensus!)
                canonical = cls.compute_consensus_canonical_name(cluster_offers, brand=brand)

                if art_type == "case" and "custodia" not in canonical.lower() and "case" not in canonical.lower():
                    canonical += " (Custodia)"
                elif art_type == "strap" and "cinturino" not in canonical.lower():
                    canonical += " (Cinturino)"
                elif art_type == "pack" and "pack" not in canonical.lower():
                    canonical += " (Bundle/Pack)"
                elif art_type == "jacket" and not any(w in canonical.lower() for w in ("giacca", "jacket", "gilet")):
                    canonical += " (Giacca)"
                elif art_type == "pants" and not any(w in canonical.lower() for w in ("pantaloni", "pantaloncini", "shorts", "tights", "leggings")):
                    canonical += " (Pantaloni/Shorts)"
                elif art_type == "top" and not any(w in canonical.lower() for w in ("maglia", "maglietta", "t-shirt", "canotta", "top")):
                    canonical += " (Maglia)"
                elif art_type == "racket" and not any(w in canonical.lower() for w in ("racchetta", "pala", "racket")):
                    canonical += " (Racchetta Padel)"
                elif art_type == "trainer" and not any(w in canonical.lower() for w in ("rullo", "trainer")):
                    canonical += " (Rullo Smart)"

                if gender in ("Donna", "Junior") and gender.lower() not in canonical.lower():
                    canonical += f" ({gender})"

                sorted_offers = sorted(cluster_offers, key=lambda o: o.price)
                image = next((o.image_url for o in cluster_offers if o.image_url), None)

                # Collect and deduplicate all distinct images across matching offers
                gallery = []
                if image:
                    gallery.append(image)
                for o in sorted_offers:
                    if o.image_url and o.image_url not in gallery:
                        gallery.append(o.image_url)
                    for g_img in o.gallery_images:
                        if g_img and g_img not in gallery:
                            gallery.append(g_img)

                groups.append(
                    MatchedProductGroup(
                        canonical_name=canonical,
                        brand=brand,
                        image_url=image,
                        gallery_images=gallery,
                        offers=sorted_offers
                    )
                )

        # Prioritize true multi-store matches, then top savings
        groups.sort(
            key=lambda g: (
                len({o.store_id for o in g.offers}) > 1,
                g.cross_store_savings or 0,
                len(g.offers)
            ),
            reverse=True
        )
        return groups
