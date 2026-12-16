from html.parser import HTMLParser
from pathlib import Path
from urllib.parse import urlparse

import pytest
import yaml

REPO_ROOT = Path(__file__).resolve().parents[1]
SITE_DIR = REPO_ROOT / "site"
SITE_URL = "https://kimanlab.online/"
SITE_HOST = urlparse(SITE_URL).netloc
REQUIRED_OPEN_GRAPH = ("og:title", "og:description", "og:url", "og:type")


class PageHead(HTMLParser):
    def __init__(self) -> None:
        super().__init__()
        self.lang = None
        self.title = ""
        self.meta = {}
        self.canonical = None
        self.h1_count = 0
        self.resource_urls = []
        self._in_title = False

    def handle_starttag(self, tag, attrs):
        attributes = dict(attrs)
        if tag == "html":
            self.lang = attributes.get("lang")
        elif tag == "title":
            self._in_title = True
        elif tag == "meta":
            key = attributes.get("name") or attributes.get("property")
            if key:
                self.meta[key] = attributes.get("content", "")
        elif tag == "link" and attributes.get("rel") == "canonical":
            self.canonical = attributes.get("href")
        elif tag == "link" and attributes.get("href"):
            self.resource_urls.append(attributes["href"])
        elif tag == "h1":
            self.h1_count += 1
        elif tag in ("script", "img") and attributes.get("src"):
            self.resource_urls.append(attributes["src"])

    def handle_endtag(self, tag):
        if tag == "title":
            self._in_title = False

    def handle_data(self, data):
        if self._in_title:
            self.title += data


@pytest.fixture(scope="module")
def page():
    parser = PageHead()
    parser.feed((SITE_DIR / "index.html").read_text())
    return parser


def test_page_is_english_with_a_title_and_description(page):
    assert page.lang == "en"
    assert page.title.strip()
    assert page.meta.get("description", "").strip()


def test_page_points_search_engines_at_the_apex_domain(page):
    assert page.canonical == SITE_URL
    assert page.meta.get("og:url") == SITE_URL


def test_page_has_open_graph_tags_for_link_previews(page):
    missing = [key for key in REQUIRED_OPEN_GRAPH if not page.meta.get(key, "").strip()]
    assert missing == []


def test_page_has_exactly_one_main_heading(page):
    assert page.h1_count == 1


def test_page_loads_nothing_from_other_hosts(page):
    external = [url for url in page.resource_urls if urlparse(url).netloc not in ("", SITE_HOST)]
    assert external == []


def test_robots_file_points_to_the_sitemap():
    robots = (SITE_DIR / "robots.txt").read_text()
    assert f"Sitemap: {SITE_URL}sitemap.xml" in robots


def test_sitemap_lists_the_apex_domain():
    sitemap = (SITE_DIR / "sitemap.xml").read_text()
    assert f"<loc>{SITE_URL}</loc>" in sitemap


def test_page_does_not_name_any_private_app():
    apps = yaml.safe_load((REPO_ROOT / "apps.yaml").read_text())["apps"]
    page_text = (SITE_DIR / "index.html").read_text().lower()
    private_apps = [
        app for app in apps if "expose" in app and (app["expose"].get("access") or "private") != "public"
    ]
    named = [
        app["name"]
        for app in private_apps
        if app["name"] in page_text or app["expose"]["hostname"] in page_text
    ]
    assert named == []
