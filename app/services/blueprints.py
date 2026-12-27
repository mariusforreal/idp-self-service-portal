"""Golden Path blueprint catalog. Add a dict entry + a chart dir to extend."""
import re
from dataclasses import dataclass

NAME_RE = re.compile(r"^[a-z][a-z0-9-]{2,30}[a-z0-9]$")
ENVIRONMENTS = ("dev", "staging", "prod")


@dataclass(frozen=True)
class Blueprint:
    id: str
    title: str
    description: str
    postgres: bool


BLUEPRINTS = {
    "python-postgres": Blueprint(
        id="python-postgres",
        title="Hardened Python Microservice + Postgres",
        description=(
            "Non-root, read-only-rootfs Deployment, NetworkPolicy, resource "
            "limits, Ingress and a Postgres StatefulSet. Kyverno-compliant."
        ),
        postgres=True,
    ),
}


class ValidationError(ValueError):
    """Raised for invalid user input; message is safe to show in the UI."""


def validate(name: str, environment: str, blueprint_id: str) -> Blueprint:
    if blueprint_id not in BLUEPRINTS:
        raise ValidationError("Unknown blueprint.")
    if environment not in ENVIRONMENTS:
        raise ValidationError(f"Environment must be one of: {', '.join(ENVIRONMENTS)}.")
    if not NAME_RE.fullmatch(name or ""):
        raise ValidationError(
            "App name must be 4-32 chars: lowercase letters, digits, '-', "
            "starting with a letter and not ending with '-'."
        )
    return BLUEPRINTS[blueprint_id]
