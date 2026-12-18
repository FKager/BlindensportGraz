"""Accessibility check of the web UI with axe-core (WCAG 2.2 A + AA).

Opens every page in a headless Chromium, signed out and then signed in as
the local root from supabase/seed.sql (with sample-data.sql loaded, so
tables and reports have rows), and runs axe on it. Fails on every
violation not listed in accepted.txt (one "rule-id route" per line, with a
reason as a comment). Also runs the WCAG AAA and axe best-practice rules,
but only reports those ("report" lines): they never fail the check, so we
can decide rule by rule which ones become requirements.
Locally: scripts/a11y-audit.sh --web (also from scripts/test-local.sh web);
by hand on GitHub: .github/workflows/webui-a11y.yml.

    python axe_check.py http://127.0.0.1:8080 root@example.test localroot123 [route ...]

With routes ("/" = start page), only those pages are checked
(scripts/a11y-audit.sh passes the pages of the changed files).
"""
import os
import pathlib
import sys

from axe_playwright_python.sync_playwright import Axe
from playwright.sync_api import sync_playwright

PUBLIC = ["", "login", "registrieren", "passwort-vergessen"]
SIGNED_IN = ["uebersicht", "termine", "teams", "mitglieder", "aenderungsantraege", "konten",
             "rollen", "protokoll", "sportarten", "budget", "aktivitaeten", "abrechnung", "trainingsfrequenzliste",
             "favoriten", "willkommen", "mcp-tokens"]
TAGS = ["wcag2a", "wcag2aa", "wcag21a", "wcag21aa", "wcag22a", "wcag22aa"]
REPORT_TAGS = ["wcag2aaa", "best-practice"]  # reported, never failing


def accepted() -> set[tuple[str, str]]:
    path = pathlib.Path(__file__).with_name("accepted.txt")
    pairs = set()
    for line in path.read_text().splitlines() if path.exists() else []:
        line = line.split("#", 1)[0].strip()
        if line:
            rule, route = line.split()
            pairs.add((rule, "" if route == "/" else route))
    return pairs


def violations(page, axe, route: str, tags: list[str], skip: set[str] = frozenset()) -> list[tuple[str, str, str]]:
    result = axe.run(page, options={"runOnly": {"type": "tag", "values": tags}})
    found = []
    for violation in result.response["violations"]:
        if violation["id"] in skip:
            continue
        targets = "; ".join(" ".join(map(str, node["target"])) for node in violation["nodes"][:3])
        found.append((violation["id"], route, f'{violation["impact"]}: {violation["help"]} [{len(violation["nodes"])}x] {targets}'))
    return found


REPORTED: list[tuple[str, str, str]] = []


def check(page, axe, route: str) -> list[tuple[str, str, str]]:
    page.wait_for_load_state("networkidle")
    page.wait_for_timeout(500)  # Vaadin renders after the first response
    found = violations(page, axe, route, TAGS)
    # A rule tagged both AA and best-practice is already a failure above.
    REPORTED.extend(violations(page, axe, route, REPORT_TAGS, skip={f[0] for f in found}))
    return found


def main() -> int:
    base, email, password = sys.argv[1].rstrip("/"), sys.argv[2], sys.argv[3]
    only = {"" if r == "/" else r.strip("/") for r in sys.argv[4:]}
    unknown = only - set(PUBLIC) - set(SIGNED_IN)
    if unknown:
        print(f"unknown routes: {', '.join(sorted(unknown))} (not in PUBLIC/SIGNED_IN)")
        return 1
    public = [r for r in PUBLIC if not only or r in only]
    signed_in = [r for r in SIGNED_IN if not only or r in only]
    axe = Axe()
    findings = []
    with sync_playwright() as p:
        browser = p.chromium.launch()
        # A11Y_COLOR_SCHEME=dark checks the dark colours (the app follows the
        # system setting); default light.
        scheme = os.environ.get("A11Y_COLOR_SCHEME", "light")
        page = browser.new_page(locale="de-AT", color_scheme=scheme)
        for route in public:
            page.goto(f"{base}/{route}")
            findings += check(page, axe, route)
        if not signed_in:
            browser.close()
            return report(findings)
        page.goto(f"{base}/login")
        page.get_by_label("E-Mail").fill(email)
        page.get_by_label("Passwort").fill(password)
        page.get_by_role("button", name="Anmelden").click()
        page.wait_for_url(lambda url: "/login" not in url, timeout=15_000)
        for route in signed_in:
            page.goto(f"{base}/{route}")
            if "/login" in page.url:
                findings.append(("not-signed-in", route, "redirected to /login"))
                continue
            findings += check(page, axe, route)
        browser.close()
    return report(findings)


def report(findings: list[tuple[str, str, str]]) -> int:
    allowed = accepted()
    new = [f for f in findings if (f[0], f[1]) not in allowed]
    for rule, route, detail in findings:
        mark = "accepted" if (rule, route) in allowed else "FAIL"
        print(f"{mark:8} /{route:24} {rule:28} {detail}")
    for rule, route, detail in REPORTED:
        print(f"{'report':8} /{route:24} {rule:28} {detail}")
    print(f"{len(findings)} findings, {len(new)} not accepted; "
          f"{len(REPORTED)} AAA/best-practice findings reported (not failing)")
    return 1 if new else 0


if __name__ == "__main__":
    sys.exit(main())
