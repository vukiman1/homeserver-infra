#!/usr/bin/env python3
import re
import sys
from pathlib import Path, PurePosixPath

import yaml

APP_KEYS = frozenset({"name", "data", "data_files", "backup", "env", "expose", "release", "databases"})
EXPOSE_KEYS = frozenset({"hostname", "service", "access", "private_path", "open_paths"})
RELEASE_KEYS = frozenset({"repository", "branch", "image", "compose", "env", "env_example", "hook", "notify", "files"})
RELEASE_REQUIRED = ("repository", "branch", "image", "compose", "env")
RELEASE_PATHS = ("compose", "env", "env_example", "hook", "notify")
DATABASE_KEYS = frozenset({"service", "engine"})
ACCESS_VALUES = ("private", "public")
BACKUP_VALUES = ("stop", "pause")
ENGINES = ("postgres",)
RESERVED_RELEASE_FILES = frozenset({"compose.yaml", ".env", ".previous", "backup"})
TUNNEL_NETWORK = "tunnel"
LANDING_PAGE_HOSTNAME = "kimanlab.online"
BIND_IP = "${BIND_IP}"
HOSTNAME = re.compile(r"^(?=.{1,253}$)([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,63}$")
REPOSITORY = re.compile(r"^[A-Za-z0-9-]+/[A-Za-z0-9._-]+$")
BRANCH = re.compile(r"^[A-Za-z0-9._/-]+$")
IMAGE = re.compile(r"^[a-z0-9.-]+(:[0-9]+)?(/[a-z0-9._-]+)+(:[A-Za-z0-9._-]{1,128})?$")
PRIVATE_PATH = re.compile(r"^(/[a-z0-9_-]+)+$")
OPEN_PATH = re.compile(r"^(/join|/new|(/[a-z0-9_.-]+){2,})$")
SERVICE_ADDRESS = re.compile(r"^[a-z0-9][a-z0-9_.-]*:[0-9]{1,5}$")


def load_yaml(path: Path) -> object:
    return yaml.safe_load(path.read_text(encoding="utf-8"))


def is_string_list(value: object) -> bool:
    return isinstance(value, list) and all(isinstance(item, str) and item for item in value)


def is_inside_app_directory(path: str) -> bool:
    parts = PurePosixPath(path).parts
    return bool(parts) and not PurePosixPath(path).is_absolute() and ".." not in parts


def is_pinned(image: str) -> bool:
    if "@sha256:" in image:
        return True
    _, separator, tag = image.rsplit("/", 1)[-1].partition(":")
    return bool(separator) and tag not in ("", "latest")


def is_bound_to_bind_ip(port: object) -> bool:
    if isinstance(port, dict):
        return port.get("host_ip") == BIND_IP
    return str(port).startswith(f"{BIND_IP}:")


def unknown_keys(label: str, mapping: dict, allowed: frozenset) -> list:
    return [f"{label}: unknown key '{key}'" for key in sorted(set(mapping) - allowed, key=str)]


def validate_service(app: str, name: str, service: dict) -> list:
    errors = []
    image = service.get("image", "")
    if not is_pinned(image):
        errors.append(f"{app}: service {name} image '{image}' must be pinned to a version")
    for port in service.get("ports", []):
        if not is_bound_to_bind_ip(port):
            errors.append(f"{app}: service {name} port '{port}' must bind to {BIND_IP}")
    return errors


def validate_expose(app: str, expose: object, services: dict | None) -> list:
    """services is None for an app whose compose file lives in its own repository."""
    if not isinstance(expose, dict):
        return [f"{app}: expose must be a mapping"]
    errors = unknown_keys(f"{app}: expose", expose, EXPOSE_KEYS)
    if "access" in expose and expose["access"] not in ACCESS_VALUES:
        errors.append(f"{app}: access must be one of {', '.join(ACCESS_VALUES)}, got {expose['access']!r}")
    if "private_path" in expose:
        path = expose["private_path"]
        if not isinstance(path, str) or not PRIVATE_PATH.fullmatch(path):
            errors.append(f"{app}: private_path must look like /admin, got {path!r}")
        if expose.get("access") != "public":
            errors.append(f"{app}: private_path only applies to an app with access: public")
    if "open_paths" in expose:
        paths = expose["open_paths"]
        if not is_string_list(paths) or not all(OPEN_PATH.fullmatch(path) for path in paths):
            errors.append(f"{app}: open_paths must list paths at least two levels deep, like /api/hook, or be /join or /new, got {paths!r}")
        if expose.get("access") == "public":
            errors.append(f"{app}: open_paths only applies to an app with access: private")
    hostname = expose.get("hostname")
    if not isinstance(hostname, str) or not HOSTNAME.match(hostname):
        errors.append(f"{app}: hostname must be a lowercase DNS name, got {hostname!r}")
    elif hostname == LANDING_PAGE_HOSTNAME:
        errors.append(f"{app}: hostname {LANDING_PAGE_HOSTNAME} is reserved for the landing page")
    address = expose.get("service")
    if not isinstance(address, str) or not SERVICE_ADDRESS.match(address):
        return errors + [f"{app}: expose service must look like name:port, got {address!r}"]
    if services is None:
        return errors
    target = address.partition(":")[0]
    if target not in services:
        errors.append(f"{app}: expose service '{target}' is not defined in its compose file")
    elif TUNNEL_NETWORK not in services[target].get("networks", []):
        errors.append(f"{app}: service {target} must join network '{TUNNEL_NETWORK}'")
    return errors


def validate_release(app: str, release: object) -> list:
    if not isinstance(release, dict):
        return [f"{app}: release must be a mapping"]
    errors = unknown_keys(f"{app}: release", release, RELEASE_KEYS)
    errors += [f"{app}: release needs '{key}'" for key in RELEASE_REQUIRED if not release.get(key)]
    checks = (("repository", REPOSITORY, "owner/name"), ("branch", BRANCH, "a branch name"),
              ("image", IMAGE, "registry/name[:tag] without a digest"))
    for key, pattern, shape in checks:
        value = release.get(key)
        if value is not None and not (isinstance(value, str) and pattern.match(value)):
            errors.append(f"{app}: release {key} must be {shape}, got {value!r}")
    for key in RELEASE_PATHS:
        value = release.get(key)
        if value is not None and not (isinstance(value, str) and is_inside_app_directory(value)):
            errors.append(f"{app}: release {key} must be a relative path inside the repository, got {value!r}")
    files = release.get("files", [])
    if not is_string_list(files):
        return errors + [f"{app}: release files must be a list of strings"]
    for path in files:
        if not is_inside_app_directory(path):
            errors.append(f"{app}: release file '{path}' must be a relative path inside the repository")
        elif PurePosixPath(path).parts[0] in RESERVED_RELEASE_FILES:
            errors.append(f"{app}: release file '{path}' would overwrite a file the server manages")
    return errors


def validate_databases(app: str, databases: object, services: dict | None) -> list:
    if not isinstance(databases, list) or not all(isinstance(database, dict) for database in databases):
        return [f"{app}: databases must be a list of mappings"]
    errors = []
    for database in databases:
        errors += unknown_keys(f"{app}: database", database, DATABASE_KEYS)
        service = database.get("service")
        if not isinstance(service, str) or not service:
            errors.append(f"{app}: every database needs a service")
        elif services is not None and service not in services:
            errors.append(f"{app}: database service '{service}' is not defined in its compose file")
        if database.get("engine") not in ENGINES:
            errors.append(f"{app}: database engine must be one of {', '.join(ENGINES)}, got {database.get('engine')!r}")
    services_named = [str(database.get("service")) for database in databases]
    return errors + [f"{app}: {error}" for error in find_duplicates(services_named, "database service")]


def validate_data(name: str, app: dict) -> list:
    errors = []
    if "backup" in app and app["backup"] not in BACKUP_VALUES:
        errors.append(f"{name}: backup must be one of {', '.join(BACKUP_VALUES)}, got {app['backup']!r}")
    for key in ("data", "data_files", "env"):
        if not is_string_list(app.get(key, [])):
            errors.append(f"{name}: {key} must be a list of strings")
        elif key != "env":
            errors += [
                f"{name}: {key} path '{path}' must stay inside the app directory"
                for path in app.get(key, [])
                if not is_inside_app_directory(path)
            ]
    return errors


def load_services(root: Path, name: str, released: bool) -> tuple:
    app_dir = root / "apps" / name
    compose_path = app_dir / "compose.yaml"
    if released:
        error = f"{name}: a released app keeps its files in its own repository, remove apps/{name}"
        return None, [error] if app_dir.exists() else []
    if not compose_path.is_file():
        return None, [f"{name}: missing {compose_path.relative_to(root)}"]
    services = load_yaml(compose_path).get("services", {})
    errors = [error for service_name, service in services.items() for error in validate_service(name, service_name, service)]
    return services, errors


def validate_app(root: Path, app: dict) -> list:
    name = app.get("name")
    if not isinstance(name, str) or not name:
        return [f"every app needs a name, got {app!r}"]
    released = "release" in app
    errors = unknown_keys(name, app, APP_KEYS) + validate_data(name, app)
    if released:
        errors += validate_release(name, app["release"])
        if "env" in app:
            errors.append(f"{name}: a released app reads its env from its own repository, remove env")
    services, compose_errors = load_services(root, name, released)
    errors += compose_errors
    if services is None and not released:
        return errors
    if "expose" in app:
        errors += validate_expose(name, app["expose"], services)
    if "databases" in app:
        errors += validate_databases(name, app["databases"], services)
    return errors


def find_duplicates(values: list, label: str) -> list:
    return [f"duplicate {label} '{value}'" for value in sorted(set(values)) if values.count(value) > 1]


def validate(root: Path) -> list:
    try:
        document = load_yaml(root / "apps.yaml")
    except (OSError, yaml.YAMLError) as error:
        return [f"apps.yaml cannot be read: {error}"]
    apps = document.get("apps") if isinstance(document, dict) else None
    if not isinstance(apps, list) or not apps or not all(isinstance(app, dict) for app in apps):
        return ["apps.yaml must contain a non-empty 'apps' list of mappings"]
    errors = [error for app in apps for error in validate_app(root, app)]
    errors += find_duplicates([str(app.get("name")) for app in apps], "app name")
    hostnames = [
        str(app["expose"].get("hostname")) for app in apps if isinstance(app.get("expose"), dict)
    ]
    return errors + find_duplicates(hostnames, "hostname")


def main() -> int:
    errors = validate(Path(__file__).resolve().parents[1])
    for error in errors:
        print(error, file=sys.stderr)
    return 1 if errors else 0


if __name__ == "__main__":
    sys.exit(main())
