"""IDP self-service portal: FastAPI + HTMX."""
from pathlib import Path
from urllib.parse import urlparse

from fastapi import FastAPI, Form, Request
from fastapi.responses import HTMLResponse, JSONResponse
from fastapi.staticfiles import StaticFiles
from fastapi.templating import Jinja2Templates

from app.config import load_settings
from app.services import scaffold
from app.services.blueprints import BLUEPRINTS, ENVIRONMENTS, ValidationError, validate
from app.services.github_pr import PullRequestError, open_pull_request

BASE = Path(__file__).resolve().parent
app = FastAPI(title="IDP Self-Service Portal", docs_url=None, redoc_url=None, openapi_url=None)
app.mount("/static", StaticFiles(directory=BASE / "static"), name="static")
templates = Jinja2Templates(directory=BASE / "templates")  # autoescape on for .html

CSP = (
    "default-src 'self'; script-src 'self'; style-src 'self'; img-src 'self' data:; "
    "object-src 'none'; base-uri 'none'; frame-ancestors 'none'; form-action 'self'"
)


@app.middleware("http")
async def security_headers(request: Request, call_next):
    # CSRF defence for state-changing calls: same-origin only.
    if request.method == "POST":
        origin = request.headers.get("origin")
        if origin and urlparse(origin).netloc != request.headers.get("host"):
            return JSONResponse({"detail": "cross-origin request blocked"}, status_code=403)
    response = await call_next(request)
    response.headers["Content-Security-Policy"] = CSP
    response.headers["X-Content-Type-Options"] = "nosniff"
    response.headers["X-Frame-Options"] = "DENY"
    response.headers["Referrer-Policy"] = "no-referrer"
    response.headers["Permissions-Policy"] = "geolocation=(), camera=(), microphone=()"
    response.headers["Cache-Control"] = "no-store"
    return response


@app.get("/healthz")
async def healthz() -> dict:
    return {"status": "ok"}


@app.get("/", response_class=HTMLResponse)
async def index(request: Request):
    return templates.TemplateResponse(
        request,
        "index.html",
        {"blueprints": BLUEPRINTS.values(), "environments": ENVIRONMENTS,
         "dry_run": load_settings().dry_run},
    )


@app.post("/scaffold", response_class=HTMLResponse)
async def create_scaffold(
    request: Request,
    name: str = Form(...),
    environment: str = Form(...),
    blueprint: str = Form(...),
):
    settings = load_settings()
    ctx: dict = {"name": name, "environment": environment, "blueprint": blueprint}
    try:
        validate(name, environment, blueprint)
        files = scaffold.render(settings, name, environment, blueprint)
        ctx["files"] = sorted(files)
        if settings.dry_run:
            ctx["dry_run"] = True
        else:
            pr = open_pull_request(settings, name, environment, blueprint, files)
            ctx["pr"] = pr
            ctx["checks_url"] = f"{pr.url}/checks"
            ctx["preview_url"] = (
                f"http://pr-{pr.number}.{settings.preview_domain}:{settings.preview_port}"
            )
            ctx["image"] = f"ghcr.io/{settings.gitops_repo.split('/')[0].lower()}/{name}"
        status = 200
    except (ValidationError, PullRequestError) as exc:
        ctx["error"] = str(exc)
        status = 422 if isinstance(exc, ValidationError) else 502
    return templates.TemplateResponse(request, "_result.html", ctx, status_code=status)
