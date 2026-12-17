import asyncio
import os
import random
import time
from datetime import datetime, timezone
from urllib.parse import urlencode, urlparse

from fastapi import FastAPI
from playwright.async_api import async_playwright
from pydantic import BaseModel, Field

WP_INTERNAL_URL = os.getenv("WP_INTERNAL_URL", "http://wordpress").rstrip("/")
WP_PUBLIC_URL = os.getenv("WP_PUBLIC_URL", "http://localhost:8080").rstrip("/")
PH_KEY = os.getenv("POSTHOG_PROJECT_API_KEY", "")
PH_HOST = os.getenv("POSTHOG_INGEST_HOST", "https://us.i.posthog.com").rstrip("/")

app = FastAPI(title="Playwright runner")


class User(BaseModel):
    username: str
    email: str
    first_name: str = ""
    last_name: str = ""
    gender: str = ""
    phone: str = ""
    city: str = ""
    job: str = ""
    birthdate: str = ""
    persona: str = "reader"          # reader | explorer | buyer -> scroll depth profile
    device: str = "desktop"          # desktop | mobile
    plan: str = "free"
    utm_source: str | None = None
    utm_campaign: str | None = None
    page_views: int = Field(3, ge=1, le=20)
    # --- heatmap behaviour ---
    interact: bool = True                              # scroll + click on every browsed page
    clicks_per_page: int = Field(3, ge=0, le=20)
    dwell_ms: int = Field(1200, ge=0, le=15000)        # time spent per page; use >= 5500 so PostHog's
                                                       # native heatmap buffer (5 s flush) is sent before leaving


class RunRequest(BaseModel):
    users: list[User]
    concurrency: int = Field(5, ge=1, le=10)
    browse_paths: list[str] | None = None   # None -> tự khám phá link của WordPress
    flush_wait_ms: int = Field(6000, ge=0, le=20000)   # chờ cuối cùng để SDK gửi hết heatmap buffer


def now_iso() -> str:
    return datetime.now(timezone.utc).isoformat()


def is_capture(url: str) -> bool:
    """Request mà posthog-js gửi event tới PostHog."""
    return url.startswith(PH_HOST) and ("/e/" in url or "/i/v0/e/" in url or "/batch" in url)


async def ph_ready(page, timeout: int = 8000) -> bool:
    """Chờ posthog-js tải xong trong trang."""
    try:
        await page.wait_for_function("() => window.posthog && window.posthog.__loaded === true", timeout=timeout)
        return True
    except Exception:
        return False


IDENTIFY_JS = """([id, props, once, extra]) => {
  if (!window.posthog) return false;
  posthog.identify(id, props, once);
  posthog.capture('lab_user_registered', extra);
  return true;
}"""

# Clicks made by the simulator must not navigate away (links / submit buttons) - the page
# still receives the click event, so PostHog and the lab tracker record it.
NAV_GUARD_JS = """() => {
  if (window.__labGuard) return;
  window.__labGuard = true;
  window.__labBlock = false;
  window.addEventListener('click', (e) => {
    if (!window.__labBlock) return;
    const t = e.target && e.target.closest
      ? e.target.closest('a, button, input[type=submit], [type=submit]') : null;
    if (t) e.preventDefault();
  }, true);
}"""

CANDIDATES_JS = """() => {
  const weights = {A: 5, BUTTON: 5, INPUT: 4, H1: 3, H2: 3, H3: 2, IMG: 2, P: 1};
  const out = [];
  document.querySelectorAll('a, button, h1, h2, h3, img, p, input[type=submit]').forEach((el) => {
    const r = el.getBoundingClientRect();
    if (r.width < 8 || r.height < 8) return;
    const x = r.left + r.width / 2, y = r.top + r.height / 2;
    if (x < 0 || x > window.innerWidth || y < 0 || y > window.innerHeight) return;
    out.push({ x, y, w: weights[el.tagName] || 1 });
  });
  return out;
}"""

DOC_HEIGHT_JS = "() => Math.max(document.documentElement.scrollHeight, document.body ? document.body.scrollHeight : 0)"

# persona -> (min, max) fraction of the scrollable height the user reaches
SCROLL_PROFILE = {"reader": (0.6, 1.0), "explorer": (0.3, 0.8), "buyer": (0.1, 0.5)}


async def click_somewhere(page, user: User) -> bool:
    """Click a visible element (75 %, creates hot spots) or a random point (25 %)."""
    vp = page.viewport_size or {"width": 1280, "height": 800}
    cands = await page.evaluate(CANDIDATES_JS)
    if cands and random.random() < 0.75:
        c = random.choices(cands, weights=[k["w"] for k in cands], k=1)[0]
        x, y = c["x"] + random.uniform(-12, 12), c["y"] + random.uniform(-6, 6)
    else:
        x, y = random.uniform(10, vp["width"] - 10), random.uniform(10, vp["height"] - 10)
    x = min(max(x, 1), vp["width"] - 1)
    y = min(max(y, 1), vp["height"] - 1)
    await page.evaluate("() => { window.__labBlock = true; }")
    try:
        if user.device == "mobile":
            await page.touchscreen.tap(x, y)
        else:
            await page.mouse.move(x, y, steps=random.randint(3, 8))
            await page.mouse.click(x, y)
    finally:
        await page.evaluate("() => { window.__labBlock = false; }")
    return True


async def simulate_interaction(page, user: User) -> int:
    """Scroll like a human (depth by persona) and click a few times. Returns clicks made."""
    await page.evaluate(NAV_GUARD_JS)
    vp = page.viewport_size or {"width": 1280, "height": 800}
    total_h = await page.evaluate(DOC_HEIGHT_JS)
    max_scroll = max(0, total_h - vp["height"])
    lo, hi = SCROLL_PROFILE.get(user.persona, (0.3, 0.8))
    target = max_scroll * random.uniform(lo, hi)

    clicks_left, done, pos = user.clicks_per_page, 0, 0
    while pos < target:
        step = random.randint(200, 450)
        await page.evaluate("(s) => window.scrollBy(0, s)", step)
        pos += step
        await page.wait_for_timeout(random.randint(120, 320))
        if clicks_left and random.random() < 0.5:
            done += int(await click_somewhere(page, user))
            clicks_left -= 1
    while clicks_left:
        done += int(await click_somewhere(page, user))
        clicks_left -= 1
        await page.wait_for_timeout(random.randint(100, 300))
    if user.dwell_ms:
        await page.wait_for_timeout(user.dwell_ms)
    return done


async def discover_paths(browser) -> list[str]:
    """Đọc link nội bộ từ trang chủ để mỗi user duyệt các trang khác nhau."""
    ctx = await browser.new_context()
    page = await ctx.new_page()
    page.set_default_timeout(15000)
    host = urlparse(WP_INTERNAL_URL).netloc
    skip = ("wp-login", "wp-admin", "wp-json", "feed", "xmlrpc", "wp-content")
    found = {"/"}
    try:
        for entry in ("/", "/?paged=2"):
            await page.goto(f"{WP_INTERNAL_URL}{entry}", wait_until="domcontentloaded")
            hrefs = await page.eval_on_selector_all("a[href]", "els => els.map(e => e.href)")
            for h in hrefs:
                u = urlparse(h)
                if u.netloc != host or any(s in u.path for s in skip):
                    continue
                found.add((u.path or "/") + (f"?{u.query}" if u.query else ""))
    except Exception:
        pass
    finally:
        await ctx.close()
    return sorted(found)[:50] or ["/"]


async def run_one(pw, browser, sem: asyncio.Semaphore, user: User, paths: list[str], progress: dict,
                  flush_wait_ms: int) -> dict:
    async with sem:
        res = {
            "email": user.email,
            "username": user.username,
            "register_status": "unknown",
            "register_error": "",
            "pages_visited": 0,
            "interactions": 0,
            "posthog_loaded": False,
            "posthog_requests": 0,
            "posthog_requests_ok": 0,
            "tracking_ok": False,
        }
        ctx_opts = {"locale": "vi-VN", "viewport": {"width": 1280, "height": 800}}
        if user.device == "mobile":
            ctx_opts = {**pw.devices["Pixel 7"], "locale": "vi-VN"}
        ctx = await browser.new_context(**ctx_opts)
        page = await ctx.new_page()
        page.set_default_timeout(15000)

        def on_response(resp):
            if is_capture(resp.url):
                res["posthog_requests"] += 1
                if resp.status < 400:
                    res["posthog_requests_ok"] += 1

        page.on("response", on_response)
        utm = {k: v for k, v in {"utm_source": user.utm_source, "utm_campaign": user.utm_campaign}.items() if v}

        try:
            # 1) Landing page (kèm UTM) -> posthog-js tự gửi $pageview
            landing = "/" + (f"?{urlencode(utm)}" if utm else "")
            await page.goto(f"{WP_INTERNAL_URL}{landing}", wait_until="load")
            res["posthog_loaded"] = await ph_ready(page)
            res["pages_visited"] += 1
            if user.interact:
                res["interactions"] += await simulate_interaction(page, user)

            # 2) Đăng ký tài khoản như người dùng thật
            await page.goto(f"{WP_INTERNAL_URL}/wp-login.php?action=register", wait_until="load")
            res["pages_visited"] += 1
            await page.fill("#user_login", user.username)
            await page.fill("#user_email", user.email)
            await page.click("#wp-submit")
            await page.wait_for_load_state("load")
            res["pages_visited"] += 1

            if "checkemail=registered" in page.url:
                res["register_status"] = "registered"
                # 3) Gắn danh tính trong trình duyệt (posthog.identify) + event nghiệp vụ
                if await ph_ready(page):
                    await page.evaluate(
                        IDENTIFY_JS,
                        [
                            user.email,
                            {
                                "email": user.email,
                                "username": user.username,
                                "first_name": user.first_name,
                                "last_name": user.last_name,
                                "gender": user.gender,
                                "phone": user.phone,
                                "city": user.city,
                                "job": user.job,
                                "birthdate": user.birthdate,
                                "persona": user.persona,
                                "device": user.device,
                                "plan": user.plan,
                                "source": "playwright-lab",
                            },
                            utm,
                            {"plan": user.plan, "persona": user.persona},
                        ],
                    )
            else:
                res["register_status"] = "failed"
                err = page.locator("#login_error")
                if await err.count():
                    res["register_error"] = (await err.inner_text()).strip()[:300]

            # 4) Duyệt thêm (page_views - 1) trang ngẫu nhiên, cuộn + click để sinh dữ liệu heatmap
            for path in random.choices(paths, k=max(0, user.page_views - 1)):
                await page.goto(f"{WP_INTERNAL_URL}{path}", wait_until="load")
                res["pages_visited"] += 1
                if user.interact:
                    res["interactions"] += await simulate_interaction(page, user)
                else:
                    await page.wait_for_timeout(random.randint(200, 600))

            # 5) Chờ SDK gửi hết event + heatmap buffer rồi mới đóng trình duyệt
            if user.interact and flush_wait_ms:
                await page.wait_for_timeout(flush_wait_ms)
            for _ in range(30):
                if res["posthog_requests_ok"] >= res["pages_visited"]:
                    break
                await page.wait_for_timeout(200)
            res["tracking_ok"] = res["posthog_loaded"] and res["posthog_requests_ok"] >= res["pages_visited"]
        except Exception as exc:  # noqa: BLE001
            res["register_status"] = "error"
            res["register_error"] = str(exc)[:300]
        finally:
            await ctx.close()

        progress["done"] += 1
        if progress["done"] % 25 == 0 or progress["done"] == progress["total"]:
            print(f"[progress] {progress['done']}/{progress['total']}", flush=True)
        return res


@app.get("/health")
def health():
    return {"status": "ok", "posthog_configured": bool(PH_KEY)}


@app.post("/run")
async def run(req: RunRequest):
    t0 = time.perf_counter()
    sem = asyncio.Semaphore(req.concurrency)
    progress = {"done": 0, "total": len(req.users)}
    async with async_playwright() as pw:
        browser = await pw.chromium.launch(headless=True, args=["--no-sandbox", "--disable-dev-shm-usage"])
        try:
            paths = req.browse_paths or await discover_paths(browser)
            results = await asyncio.gather(
                *(run_one(pw, browser, sem, u, paths, progress, req.flush_wait_ms) for u in req.users)
            )
        finally:
            await browser.close()

    summary: dict[str, int] = {}
    for r in results:
        summary[r["register_status"]] = summary.get(r["register_status"], 0) + 1
    return {
        "count": len(results),
        "summary": summary,
        "posthog_loaded": sum(1 for r in results if r["posthog_loaded"]),
        "tracking_ok": sum(1 for r in results if r["tracking_ok"]),
        "interactions": sum(r["interactions"] for r in results),
        "paths_discovered": len(paths),
        "duration_sec": round(time.perf_counter() - t0, 1),
        "results": results,
    }
