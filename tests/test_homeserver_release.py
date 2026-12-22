import contextlib
import importlib.machinery
import importlib.util
import json
import subprocess
from pathlib import Path

import pytest

REPO_ROOT = Path(__file__).resolve().parents[1]
SCRIPT = REPO_ROOT / "ansible" / "roles" / "releases" / "files" / "homeserver-release"


def load_module():
    loader = importlib.machinery.SourceFileLoader("homeserver_release", str(SCRIPT))
    spec = importlib.util.spec_from_loader(loader.name, loader)
    module = importlib.util.module_from_spec(spec)
    loader.exec_module(module)
    return module


release = load_module()

REPOSITORY = "ghcr.io/owner/shop-api"
SOURCE = "https://github.com/owner/shop"
COMPOSE_CONFIG = {
    "services": {
        "api": {"networks": {"tunnel": {"aliases": ["shop-api"]}}, "ports": [{"published": "3000", "host_ip": "127.0.0.1"}]},
        "db": {"networks": {"default": None}},
    },
    "networks": {"tunnel": {"name": "tunnel", "external": True}, "default": {"name": "shop_default"}},
}


class FakeDocker:
    """Answers the commands homeserver-release runs, as Docker, Compose and sops would."""

    def __init__(self, commit="a" * 40, digest="sha256:" + "1" * 64):
        self.commit = commit
        self.digest = digest
        self.calls = []
        self.failures = {}
        self.containers = [
            {"Service": "api", "State": "running", "Health": "healthy", "ExitCode": 0},
            {"Service": "migrate", "State": "exited", "Health": "", "ExitCode": 0},
        ]
        self.compose_config = COMPOSE_CONFIG
        self.decrypted = "SHOP_TOKEN=secret\nZALO_CHAT_ID=1\n"
        self.labels = {release.REVISION_LABEL: commit, release.SOURCE_LABEL: SOURCE}

    def fail(self, command, stderr="boom"):
        self.failures[command] = stderr

    def __call__(self, args, cwd=None, env=None, stdin=None):
        self.calls.append({"args": args, "cwd": cwd, "env": env, "stdin": stdin})
        command = " ".join(args)
        for failing, stderr in self.failures.items():
            if failing in command:
                return subprocess.CompletedProcess(args, 1, "", stderr)
        if args[:2] == ["docker", "pull"]:
            return self.done()
        if args[:3] == ["docker", "image", "inspect"]:
            details = {"RepoDigests": [f"{REPOSITORY}@{self.digest}"], "Config": {"Labels": self.labels}}
            return self.done(json.dumps(details))
        if args[0] == "sops":
            return self.done(self.decrypted)
        if args[:2] == ["docker", "compose"] and "config" in args:
            return self.done(json.dumps(self.compose_config))
        if args[:2] == ["docker", "compose"] and "ps" in args:
            return self.done("\n".join(json.dumps(container) for container in self.containers))
        return self.done()

    @staticmethod
    def done(stdout=""):
        return subprocess.CompletedProcess([], 0, stdout, "")

    def ran(self, *words):
        return [call for call in self.calls if all(word in call["args"] for word in words)]


BRANCH_COMMIT = "c" * 40


class FakeGitHub:
    def __init__(self, files):
        self.files = files
        self.head = BRANCH_COMMIT
        self.requests = []

    def __call__(self, repository, ref, path):
        self.requests.append((ref, path))
        if path not in self.files:
            raise release.ReleaseError(f"{path} does not exist at {ref} in {repository}")
        return self.files[path]

    def branch_commit(self, repository, branch):
        assert branch == "main"
        return self.head


class MemoryStore:
    def __init__(self):
        self.states = {}

    def load(self, app):
        return json.loads(json.dumps(self.states.get(app, {})))

    def save(self, app, state):
        self.states[app] = json.loads(json.dumps(state))


@pytest.fixture
def config(tmp_path):
    return release.AppConfig(
        name="shop",
        directory=tmp_path / "shop",
        repository="owner/shop",
        branch="main",
        image=f"{REPOSITORY}:latest",
        compose="deploy/compose.yaml",
        env="deploy/prod.enc.env",
        env_example=".env.example",
        notify="tools/notify.sh",
        tunnel_service="shop-api",
    )


@pytest.fixture
def docker():
    return FakeDocker()


@pytest.fixture
def github():
    return FakeGitHub(
        {
            "deploy/compose.yaml": b"services: {}\n",
            "deploy/prod.enc.env": b"encrypted-v1",
            ".env.example": b"SHOP_TOKEN=\nCOMPOSE_FILE=deploy/compose.yaml\nRELEASE_IMAGE=\n",
            "tools/notify.sh": b"cat >/dev/null\n",
        }
    )


@pytest.fixture
def store():
    return MemoryStore()


@pytest.fixture
def mails():
    return []


@pytest.fixture
def make_releaser(config, docker, github, store, mails):
    def make(**overrides):
        clock = iter(range(0, 10_000, release.HEALTH_POLL_SECONDS))
        options = {
            "config": config,
            "settings": {"SOPS_AGE_KEY_FILE": "/etc/homeserver/release-age.key"},
            "run": docker,
            "fetch": github,
            "store": store,
            "lock": contextlib.nullcontext,
            "send_mail": lambda subject, body: mails.append((subject, body)),
            "log": lambda message: None,
            "clock": lambda: next(clock),
            "sleep": lambda seconds: None,
            **overrides,
        }
        return release.Releaser(**options)

    return make


def test_new_release_is_installed_and_started(make_releaser, config, docker, store):
    assert make_releaser().sync()

    env = (config.directory / ".env").read_text()
    assert f"RELEASE_IMAGE={REPOSITORY}@{docker.digest}" in env
    assert f"RELEASE_COMMIT={docker.commit}" in env
    assert "SHOP_TOKEN=secret" in env
    assert (config.directory / ".env").stat().st_mode & 0o777 == 0o600
    assert (config.directory / "compose.yaml").read_text() == "services: {}\n"
    assert (config.directory / "tools/notify.sh").stat().st_mode & 0o777 == 0o755
    assert docker.ran("up", "-d", "--remove-orphans")
    assert store.states["shop"]["deployed"]["commit"] == docker.commit


def test_files_come_from_the_image_commit_and_env_from_the_branch(make_releaser, docker, github):
    make_releaser().sync()

    assert (docker.commit, "deploy/compose.yaml") in github.requests
    assert (docker.commit, ".env.example") in github.requests
    assert (BRANCH_COMMIT, "deploy/prod.enc.env") in github.requests
    assert (BRANCH_COMMIT, "deploy/compose.yaml") not in github.requests


def test_unchanged_release_is_not_deployed_again(make_releaser, docker):
    make_releaser().sync()
    docker.calls.clear()

    assert make_releaser().sync()
    assert not docker.ran("up")


def test_changed_env_alone_triggers_a_release(make_releaser, docker, github):
    make_releaser().sync()
    github.files["deploy/prod.enc.env"] = b"encrypted-v2"
    docker.calls.clear()

    assert make_releaser().sync()
    assert docker.ran("up", "-d", "--remove-orphans")


def test_failed_release_restores_the_previous_one(make_releaser, config, docker, store):
    make_releaser().sync()
    previous_env = (config.directory / ".env").read_text()
    docker.digest = "sha256:" + "2" * 64
    docker.commit = docker.labels[release.REVISION_LABEL] = "b" * 40
    docker.containers = [{"Service": "migrate", "State": "exited", "ExitCode": 1}]

    assert not make_releaser().sync()

    assert (config.directory / ".env").read_text() == previous_env
    assert store.states["shop"]["deployed"]["commit"] == "a" * 40
    assert store.states["shop"]["failed"]["commit"] == "b" * 40
    assert not docker.ran("down")
    assert "migrate exited with code 1" in store.states["shop"]["failed"]["error"]
    assert docker.ran("up", "-d", "--remove-orphans")[-1]["cwd"] == config.directory


def test_failed_release_is_skipped_until_retried(make_releaser, docker):
    docker.fail("up -d")
    assert not make_releaser().sync()
    docker.calls.clear()

    assert make_releaser().sync()
    assert not docker.ran("up")

    assert not make_releaser().sync(force=True)
    assert docker.ran("up")


def test_first_release_that_fails_leaves_no_files(make_releaser, config, docker):
    docker.fail("up -d")

    assert not make_releaser().sync()
    assert docker.ran("down", "--remove-orphans")
    assert not (config.directory / "compose.yaml").exists()
    assert not (config.directory / ".env").exists()


def test_unhealthy_container_fails_the_release(make_releaser, docker, store):
    docker.containers = [{"Service": "api", "State": "running", "Health": "unhealthy"}]

    assert not make_releaser().sync()
    assert "api is unhealthy" in store.states["shop"]["failed"]["error"]


def test_container_that_never_becomes_healthy_times_out(make_releaser, docker, store):
    docker.containers = [{"Service": "api", "State": "running", "Health": "starting"}]

    assert not make_releaser().sync()
    assert f"not healthy after {release.HEALTH_TIMEOUT_SECONDS}s" in store.states["shop"]["failed"]["error"]


def test_hook_replaces_the_default_start(make_releaser, config, docker, github):
    github.files["deploy/release.sh"] = b"docker compose up -d\n"
    hooked = make_releaser(config=release.AppConfig(**{**config.__dict__, "hook": "deploy/release.sh"}))

    assert hooked.sync()
    hook_call = docker.ran("bash", "deploy/release.sh")[0]
    assert hook_call["env"]["RELEASE_COMMIT"] == docker.commit
    assert not docker.ran("up", "-d", "--remove-orphans")


def test_image_without_revision_label_is_refused(make_releaser, docker):
    del docker.labels[release.REVISION_LABEL]

    with pytest.raises(release.ReleaseError, match="revision"):
        make_releaser().sync()


def test_registry_outage_is_transient(make_releaser, docker, store):
    docker.fail("docker pull", "connection refused")

    with pytest.raises(release.TransientError):
        make_releaser().sync()
    assert store.states == {}


def test_invalid_env_is_recorded_without_touching_the_app(make_releaser, config, docker, github, store):
    github.head = docker.commit
    docker.decrypted = "COMPOSE_FILE=other.yaml\n"

    assert not make_releaser().sync()
    error = store.states["shop"]["failed"]["error"]
    assert "COMPOSE_FILE is set by the server" in error
    assert "SHOP_TOKEN" in error
    assert not config.directory.exists()


def test_success_and_failure_are_notified_with_the_app_env(make_releaser, docker):
    make_releaser().sync()

    notified = docker.ran("bash")[-1]
    assert notified["args"][1].endswith("tools/notify.sh")
    assert notified["env"]["ZALO_CHAT_ID"] == "1"
    assert "a" * 7 in notified["stdin"]


def without_script(config):
    return release.AppConfig(**{**config.__dict__, "notify": None})


def test_failure_and_recovery_are_mailed_when_the_app_has_no_script(make_releaser, config, docker, mails):
    docker.fail("up -d")
    make_releaser(config=without_script(config)).sync()
    make_releaser(config=without_script(config)).sync()

    assert len(mails) == 1
    assert "shop" in mails[0][0] and "boom" in mails[0][1]

    docker.failures.clear()
    make_releaser(config=without_script(config)).sync(force=True)
    assert len(mails) == 2


def test_routine_success_is_not_mailed(make_releaser, config, mails):
    assert make_releaser(config=without_script(config)).sync()
    assert mails == []


def test_failure_is_mailed_only_when_the_app_script_cannot_report_it(make_releaser, docker, mails):
    make_releaser().sync()
    docker.digest = "sha256:" + "2" * 64
    docker.fail("up -d")
    make_releaser().sync()
    assert mails == []

    docker.fail("notify.sh")
    make_releaser().sync(force=True)
    assert len(mails) == 1


def test_mail_outage_does_not_hide_the_failure(make_releaser, config, docker, store):
    def refuse(subject, body):
        raise OSError("network is down")

    docker.fail("up -d")

    assert not make_releaser(config=without_script(config), send_mail=refuse).sync()
    assert "boom" in store.states["shop"]["failed"]["error"]


def test_new_env_waits_for_its_image_then_fails(make_releaser, docker, store, monkeypatch):
    docker.decrypted = "OTHER=1\n"
    monkeypatch.setattr(release, "now", lambda: "2026-01-01T10:00:00+00:00")
    with pytest.raises(release.TransientError, match="newer image"):
        make_releaser().sync()
    assert "failed" not in store.states["shop"]

    monkeypatch.setattr(release, "now", lambda: "2026-01-01T10:21:00+00:00")
    assert not make_releaser().sync()
    assert "SHOP_TOKEN" in store.states["shop"]["failed"]["error"]
    assert "waiting" not in store.states["shop"]


def test_new_env_is_deployed_once_its_image_arrives(make_releaser, docker, github, store):
    working_env, docker.decrypted = docker.decrypted, "OTHER=1\n"
    with pytest.raises(release.TransientError):
        make_releaser().sync()

    docker.decrypted = working_env
    docker.digest = "sha256:" + "2" * 64
    docker.labels[release.REVISION_LABEL] = github.head

    assert make_releaser().sync()
    assert store.states["shop"]["deployed"]["commit"] == github.head
    assert "waiting" not in store.states["shop"]


@pytest.mark.parametrize("branch", ["main", "feat/a.b"])
def test_branch_commit_is_read_from_the_git_server(monkeypatch, branch):
    refs = (
        b"001e# service=git-upload-pack\n0000015a" + b"a" * 40 + b" HEAD\0multi_ack symref=HEAD:refs/heads/main\n"
        + b"0044" + b"1" * 40 + b" refs/heads/main-old\n003d" + b"2" * 40 + b" refs/heads/main\n"
        + b"0041" + b"3" * 40 + b" refs/heads/feat/a.b\n0000"
    )
    github = release.GitHubFiles()
    monkeypatch.setattr(github, "read", lambda url, authorization, description: refs)

    assert github.branch_commit("owner/shop", branch) == {"main": "2", "feat/a.b": "3"}[branch] * 40
    with pytest.raises(release.ReleaseError, match="does not exist"):
        github.branch_commit("owner/shop", "gone")


def test_pin_follows_a_tag_until_unpinned(make_releaser, docker, store):
    releaser = make_releaser()

    assert releaser.pin("sha-1234567")
    assert store.states["shop"]["pin"] == f"{REPOSITORY}:sha-1234567"
    assert docker.ran("docker", "pull", f"{REPOSITORY}:sha-1234567")

    assert releaser.unpin()
    assert "pin" not in store.states["shop"]
    assert docker.ran("docker", "pull", f"{REPOSITORY}:latest")


def test_old_images_of_the_same_source_are_pruned(make_releaser, docker):
    make_releaser().sync()

    assert docker.ran("prune", f"label={release.SOURCE_LABEL}={SOURCE}")


@pytest.mark.parametrize(
    ("ports", "allowed"),
    [
        ([{"published": "80", "host_ip": "127.0.0.1"}], True),
        ([{"published": "80", "host_ip": "100.64.0.1"}], True),
        ([{"published": "80", "host_ip": "0.0.0.0"}], False),
        ([{"published": "80"}], False),
        ([{"target": 80}], True),
    ],
)
def test_published_ports_must_stay_off_the_lan(ports, allowed):
    config = {"services": {"api": {"ports": ports}}}
    assert (release.check_compose(config, ("127.0.0.1", "100.64.0.1"), None) == []) is allowed


@pytest.mark.parametrize(
    ("networks", "reachable"),
    [
        ({"tunnel": {"aliases": ["shop-api"]}}, True),
        ({"tunnel": None}, False),
        ({"default": {"aliases": ["shop-api"]}}, False),
    ],
)
def test_exposed_service_must_answer_on_the_tunnel_network(networks, reachable):
    config = {
        "services": {"api": {"networks": networks}},
        "networks": {"tunnel": {"name": "tunnel", "external": True}, "default": {"name": "shop_default"}},
    }
    assert (release.check_compose(config, ("127.0.0.1",), "shop-api") == []) is reachable


def test_service_named_like_the_exposed_one_needs_no_alias():
    config = {"services": {"shop-api": {"networks": {"edge": None}}}, "networks": {"edge": {"name": "tunnel", "external": True}}}
    assert release.check_compose(config, ("127.0.0.1",), "shop-api") == []


def test_reserved_keys_are_not_required_from_the_example():
    assert release.check_env({"A": "1"}, ["A", "COMPOSE_FILE", "RELEASE_IMAGE"]) == []


@pytest.mark.parametrize(
    ("containers", "failed", "waiting"),
    [
        ([{"Service": "api", "State": "running", "Health": ""}], 0, 0),
        ([{"Service": "migrate", "State": "exited", "ExitCode": 0}], 0, 0),
        ([{"Service": "migrate", "State": "exited", "ExitCode": 2}], 1, 0),
        ([{"Service": "api", "State": "restarting"}], 1, 0),
        ([{"Service": "api", "State": "running", "Health": "starting"}], 0, 1),
        ([{"Service": "api", "State": "created"}], 0, 1),
    ],
)
def test_health_of_containers(containers, failed, waiting):
    problems = release.health_problems(containers)
    assert (len(problems[0]), len(problems[1])) == (failed, waiting)


def test_compose_ps_output_is_read_as_lines_or_a_list():
    assert release.parse_compose_ps('{"Service": "a"}\n{"Service": "b"}\n') == [{"Service": "a"}, {"Service": "b"}]
    assert release.parse_compose_ps('[{"Service": "a"}]') == [{"Service": "a"}]
    assert release.parse_compose_ps("") == []


@pytest.mark.parametrize(
    ("reference", "repository"),
    [
        ("ghcr.io/owner/api:latest", "ghcr.io/owner/api"),
        ("ghcr.io/owner/api@sha256:abc", "ghcr.io/owner/api"),
        ("registry.local:5000/api:1.0", "registry.local:5000/api"),
        ("registry.local:5000/api", "registry.local:5000/api"),
    ],
)
def test_image_repository(reference, repository):
    assert release.image_repository(reference) == repository


@pytest.mark.parametrize(
    ("pin", "reference"),
    [
        ("sha-1234567", "ghcr.io/owner/api:sha-1234567"),
        ("sha256:abc", "ghcr.io/owner/api@sha256:abc"),
        ("ghcr.io/owner/api:v2", "ghcr.io/owner/api:v2"),
    ],
)
def test_pin_reference(pin, reference):
    assert release.pin_reference("ghcr.io/owner/api", pin) == reference


def test_dotenv_parsing():
    text = "# comment\nexport A=1\nB='two words'\nC=\"x=y\"\n\nbroken\n"
    assert release.parse_dotenv(text) == {"A": "1", "B": "two words", "C": "x=y"}
