import sys
from pathlib import Path

import pytest
import yaml

REPO_ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(REPO_ROOT / "scripts"))

from validate_apps import validate  # noqa: E402

BOUND_PORT = "${BIND_IP}:8080:8080"


def app_entry(root, name="blog", expose=None, networks=("tunnel",), ports=(), image="traefik/whoami:v1.11.0"):
    compose = {
        "services": {name: {"image": image, "networks": list(networks), "ports": list(ports)}},
        "networks": {"tunnel": {"external": True}},
    }
    app_dir = root / "apps" / name
    app_dir.mkdir(parents=True)
    (app_dir / "compose.yaml").write_text(yaml.safe_dump(compose))
    entry = {"name": name}
    if expose is not None:
        entry["expose"] = {"hostname": f"{name}.kimanlab.online", "service": f"{name}:80", **expose}
    return entry


def write_apps(root, *entries):
    (root / "apps.yaml").write_text(yaml.safe_dump({"apps": list(entries)}))
    return root


def tree(root, **options):
    return write_apps(root, app_entry(root, **options))


def test_valid_repository_has_no_errors():
    assert validate(REPO_ROOT) == []


def test_minimal_exposed_app_is_accepted(tmp_path):
    assert validate(tree(tmp_path, expose={})) == []


def test_unknown_key_is_rejected(tmp_path):
    assert "acces" in " ".join(validate(tree(tmp_path, expose={"acces": "public"})))


@pytest.mark.parametrize("access", ["Public", "", None, True])
def test_access_value_must_be_exact(tmp_path, access):
    assert validate(tree(tmp_path, expose={"access": access}))


def test_public_app_may_keep_one_path_private(tmp_path):
    assert validate(tree(tmp_path, expose={"access": "public", "private_path": "/dashboard"})) == []


@pytest.mark.parametrize("path", ["dashboard", "/", "/Dashboard", "/dashboard/", "/a*", "/dashboard\n", "", None])
def test_private_path_must_be_a_plain_path(tmp_path, path):
    assert "private_path" in " ".join(validate(tree(tmp_path, expose={"access": "public", "private_path": path})))


@pytest.mark.parametrize("access", [{}, {"access": "private"}])
def test_private_path_needs_a_public_app(tmp_path, access):
    assert "private_path" in " ".join(validate(tree(tmp_path, expose={**access, "private_path": "/dashboard"})))


def test_unknown_app_key_is_rejected(tmp_path):
    entry = {**app_entry(tmp_path), "exposed": {}}
    assert "exposed" in " ".join(validate(write_apps(tmp_path, entry)))


def test_exposed_app_must_join_tunnel_network(tmp_path):
    assert "blog" in validate(tree(tmp_path, expose={}, networks=()))[0]


def test_exposed_service_must_exist_in_compose(tmp_path):
    assert validate(tree(tmp_path, expose={"service": "missing:80"}))


@pytest.mark.parametrize(
    "port",
    ["8080:8080", "0.0.0.0:8080:8080", {"target": 80, "published": 8080}],
)
def test_port_without_bind_ip_is_rejected(tmp_path, port):
    assert validate(tree(tmp_path, ports=[port]))


def test_port_bound_to_bind_ip_is_accepted(tmp_path):
    assert validate(tree(tmp_path, ports=[BOUND_PORT])) == []


@pytest.mark.parametrize(
    "image",
    ["traefik/whoami:latest", "traefik/whoami", "registry.local:5000/whoami"],
)
def test_unpinned_image_is_rejected(tmp_path, image):
    assert validate(tree(tmp_path, image=image))


def test_duplicate_hostname_is_rejected(tmp_path):
    shared = {"hostname": "same.kimanlab.online"}
    entries = [app_entry(tmp_path, name=name, expose=shared) for name in ("one", "two")]
    assert "same.kimanlab.online" in " ".join(validate(write_apps(tmp_path, *entries)))


def test_hostname_in_another_zone_is_accepted(tmp_path):
    assert validate(tree(tmp_path, expose={"hostname": "api.example.com"})) == []


@pytest.mark.parametrize("hostname", ["blog", "Blog.example.com", "https://blog.example.com", "blog..example.com", None])
def test_malformed_hostname_is_rejected(tmp_path, hostname):
    assert "hostname" in " ".join(validate(tree(tmp_path, expose={"hostname": hostname})))


def test_apex_hostname_is_rejected(tmp_path):
    assert validate(tree(tmp_path, expose={"hostname": "kimanlab.online"}))


def test_missing_compose_file_is_rejected(tmp_path):
    assert "ghost" in " ".join(validate(write_apps(tmp_path, {"name": "ghost"})))


@pytest.mark.parametrize("backup", ["Pause", "", None, True])
def test_backup_value_must_be_exact(tmp_path, backup):
    assert validate(write_apps(tmp_path, {**app_entry(tmp_path), "backup": backup}))


@pytest.mark.parametrize("key", ["data", "data_files"])
@pytest.mark.parametrize("path", ["/etc", "../other"])
def test_data_path_outside_app_directory_is_rejected(tmp_path, key, path):
    entry = {**app_entry(tmp_path), key: [path]}
    assert validate(write_apps(tmp_path, entry))


@pytest.mark.parametrize("content", ["", "apps:\n", "apps: {}\n", "- name: blog\n", "apps:\n  - blog\n", "apps: ["])
def test_malformed_apps_file_is_reported_not_raised(tmp_path, content):
    (tmp_path / "apps.yaml").write_text(content)
    assert validate(tmp_path)


RELEASE = {
    "repository": "owner/shop",
    "branch": "main",
    "image": "ghcr.io/owner/shop-api:latest",
    "compose": "deploy/compose.yaml",
    "env": "deploy/prod.enc.env",
}


def released_app(name="shop", **overrides):
    release = {**RELEASE, **overrides.pop("release", {})}
    return {"name": name, "release": release, **overrides}


def released_tree(root, **overrides):
    return write_apps(root, released_app(**overrides))


def test_released_app_needs_no_compose_file_here(tmp_path):
    assert validate(released_tree(tmp_path)) == []


def test_released_app_with_every_option_is_accepted(tmp_path):
    entry = released_app(
        release={"env_example": ".env.example", "hook": "deploy/release.sh", "notify": "tools/notify.sh", "files": ["deploy/nginx.conf"]},
        databases=[{"service": "db", "engine": "postgres"}],
        expose={"hostname": "api.shop.example", "service": "shop-api:3000", "access": "public"},
    )
    assert validate(write_apps(tmp_path, entry)) == []


@pytest.mark.parametrize("missing", ["repository", "branch", "image", "compose", "env"])
def test_released_app_needs_every_required_key(tmp_path, missing):
    entry = released_app()
    del entry["release"][missing]
    assert missing in " ".join(validate(write_apps(tmp_path, entry)))


@pytest.mark.parametrize(
    ("key", "value"),
    [
        ("repository", "shop"),
        ("repository", "owner/shop/extra"),
        ("branch", "main branch"),
        ("image", "ghcr.io/owner/shop@sha256:abc"),
        ("image", "Shop"),
        ("compose", "/etc/compose.yaml"),
        ("env", "../prod.enc.env"),
        ("hook", "../release.sh"),
        ("files", ["../secret"]),
        ("files", "deploy/nginx.conf"),
        ("unknown", "value"),
    ],
)
def test_bad_release_value_is_rejected(tmp_path, key, value):
    assert validate(released_tree(tmp_path, release={key: value}))


@pytest.mark.parametrize("path", ["compose.yaml", ".env", ".previous/compose.yaml", "backup/db.pgdump"])
def test_release_file_cannot_overwrite_server_files(tmp_path, path):
    assert "manages" in " ".join(validate(released_tree(tmp_path, release={"files": [path]})))


def test_released_app_cannot_take_env_from_this_repository(tmp_path):
    assert "env" in " ".join(validate(released_tree(tmp_path, env=["SHOP_TOKEN"])))


def test_released_app_cannot_also_have_a_compose_file_here(tmp_path):
    app_entry(tmp_path, name="shop")
    assert "apps/shop" in " ".join(validate(released_tree(tmp_path)))


@pytest.mark.parametrize("service", ["shop-api", "shop-api:http", "https://shop-api:3000", None])
def test_released_app_expose_service_needs_a_port(tmp_path, service):
    expose = {"hostname": "api.shop.example", "service": service}
    assert "name:port" in " ".join(validate(released_tree(tmp_path, expose=expose)))


def test_database_of_an_app_here_must_exist_in_its_compose_file(tmp_path):
    entry = {**app_entry(tmp_path), "databases": [{"service": "db", "engine": "postgres"}]}
    assert "db" in " ".join(validate(write_apps(tmp_path, entry)))


def test_database_of_an_app_here_is_accepted(tmp_path):
    entry = {**app_entry(tmp_path), "databases": [{"service": "blog", "engine": "postgres"}]}
    assert validate(write_apps(tmp_path, entry)) == []


@pytest.mark.parametrize(
    "databases",
    [
        {"service": "db", "engine": "postgres"},
        [{"service": "db"}],
        [{"service": "db", "engine": "mysql"}],
        [{"engine": "postgres"}],
        [{"service": "db", "engine": "postgres", "port": 5432}],
        [{"service": "db", "engine": "postgres"}, {"service": "db", "engine": "postgres"}],
    ],
)
def test_bad_databases_are_rejected(tmp_path, databases):
    assert validate(released_tree(tmp_path, databases=databases))


def test_open_paths_of_a_private_app_are_accepted(tmp_path):
    assert validate(tree(tmp_path, expose={"access": "private", "open_paths": ["/api/hook", "/join", "/new"]})) == []


@pytest.mark.parametrize("paths", ["/api/hook", ["/"], ["/api"], ["/joins"], ["/news"], ["/api/*"], ["api/hook"], None])
def test_open_paths_must_be_narrow(tmp_path, paths):
    assert "open_paths" in " ".join(validate(tree(tmp_path, expose={"access": "private", "open_paths": paths})))


def test_open_paths_need_a_private_app(tmp_path):
    assert "open_paths" in " ".join(validate(tree(tmp_path, expose={"access": "public", "open_paths": ["/api/hook"]})))
