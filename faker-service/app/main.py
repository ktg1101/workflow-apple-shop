import random
import re
import unicodedata

from faker import Faker
from fastapi import FastAPI, Query

app = FastAPI(title="Faker service")

DOMAINS = ["example.com", "example.org", "example.net"]

# Segments used by Playwright / PostHog / heatmap comparison (desktop vs mobile).
DEVICES = [("desktop", 70), ("mobile", 30)]
PERSONAS = [("reader", 60), ("explorer", 30), ("buyer", 10)]
PLANS = [("free", 80), ("pro", 15), ("enterprise", 5)]
UTM_SOURCES = [None, "facebook", "google", "zalo", "newsletter"]
UTM_CAMPAIGNS = [None, "launch_2026", "retarget_q4", "brand"]


def pick(weighted):
    values, weights = zip(*weighted)
    return random.choices(values, weights=weights, k=1)[0]


def ascii_slug(text: str) -> str:
    """'Nguyễn Đức' -> 'nguyenduc' (username/email WordPress chỉ nhận ASCII)."""
    text = text.replace("đ", "d").replace("Đ", "D")
    text = unicodedata.normalize("NFKD", text).encode("ascii", "ignore").decode()
    return re.sub(r"[^a-z0-9]", "", text.lower())


@app.get("/health")
def health():
    return {"status": "ok"}


@app.get("/users")
def users(n: int = Query(5, ge=1, le=100), locale: str = "vi_VN"):
    fake = Faker(locale)
    seen, out = set(), []
    while len(out) < n:
        first, last = fake.first_name(), fake.last_name()
        username = f"{ascii_slug(first)}{ascii_slug(last)}{random.randint(100, 999)}"
        if username in seen:
            continue
        seen.add(username)
        out.append(
            {
                "username": username,
                "email": f"{username}@{random.choice(DOMAINS)}",
                "first_name": first,
                "last_name": last,
                "phone": fake.phone_number(),
                "city": fake.city(),
                "job": fake.job(),
                "birthdate": fake.date_of_birth(minimum_age=18, maximum_age=60).isoformat(),
                # --- behaviour segments (consumed by playwright-service) ---
                "device": pick(DEVICES),
                "persona": pick(PERSONAS),
                "plan": pick(PLANS),
                "utm_source": random.choice(UTM_SOURCES),
                "utm_campaign": random.choice(UTM_CAMPAIGNS),
                "page_views": random.randint(2, 5),
            }
        )
    return {"count": len(out), "users": out}
