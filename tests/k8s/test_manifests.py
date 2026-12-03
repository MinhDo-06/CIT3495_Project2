"""Static checks on the rendered Kubernetes manifests (Part A rubric).

Run from the repo root:  python -m pytest tests/k8s -q
Needs kubectl (for `kubectl kustomize`) and PyYAML.
The env-var contract is read from docker-compose.yml, so compose stays the single source.
"""
import copy
import pathlib
import subprocess

import pytest
import yaml

ROOT = pathlib.Path(__file__).resolve().parents[2]
APPS = ["auth", "enterdata", "showresults", "analytics"]
DATABASES = ["mysql", "mongo"]
PUBLIC = {"enterdata", "showresults"}  # the only services compose published


def render():
    out = subprocess.run(["kubectl", "kustomize", str(ROOT / "k8s" / "base")],
                         capture_output=True, text=True, check=True).stdout
    return [d for d in yaml.safe_load_all(out) if d]


def compose():
    return yaml.safe_load((ROOT / "docker-compose.yml").read_text())["services"]


def workloads(docs):
    return {d["metadata"]["name"]: d for d in docs if d["kind"] in ("Deployment", "StatefulSet")}


def services(docs):
    return {d["metadata"]["name"]: d for d in docs if d["kind"] == "Service"}


def container(w):
    return w["spec"]["template"]["spec"]["containers"][0]


# Each check returns a list of problems; empty means pass. Pure functions over the rendered docs,
# so the mutation tests below can prove each one fails on a broken manifest.

def check_workloads_exist(docs):
    w = workloads(docs)
    return [f"missing workload {n}" for n in APPS + DATABASES if n not in w]


def check_resources_and_probes(docs):
    bad = []
    for name, w in workloads(docs).items():
        c = container(w)
        for kind in ("requests", "limits"):
            r = c.get("resources", {}).get(kind, {})
            if "cpu" not in r or "memory" not in r:
                bad.append(f"{name}: needs cpu+memory {kind}")
        for probe in ("readinessProbe", "livenessProbe"):
            if probe not in c:
                bad.append(f"{name}: no {probe}")
    return bad


def check_persistence(docs):
    bad = []
    w = workloads(docs)
    for db in DATABASES:
        s = w.get(db, {})
        if s.get("kind") != "StatefulSet" or not s["spec"].get("volumeClaimTemplates"):
            bad.append(f"{db}: must be a StatefulSet with a volumeClaimTemplate")
            continue
        claim = s["spec"]["volumeClaimTemplates"][0]["metadata"]["name"]
        if claim not in [m["name"] for m in container(s).get("volumeMounts", [])]:
            bad.append(f"{db}: claim {claim} is not mounted")
    return bad


def check_env_matches_compose(docs):
    """Every env var compose gives a service, the k8s container gets too (same literal for MYSQL_USER)."""
    bad = []
    w = workloads(docs)
    for name, svc in compose().items():
        if name not in w:
            continue
        env = {e["name"]: e for e in container(w[name]).get("env", [])}
        for key, val in (svc.get("environment") or {}).items():
            if key not in env:
                bad.append(f"{name}: env {key} missing")
            elif key == "MYSQL_USER" and env[key].get("value") != val:
                bad.append(f"{name}: MYSQL_USER is {env[key].get('value')!r}, compose says {val!r}")
    return bad


def check_secrets_not_inline(docs):
    """Passwords, JWT secret and Mongo URI must come from a Secret, never a literal value."""
    bad = []
    for name, w in workloads(docs).items():
        for e in container(w).get("env", []):
            secretish = any(k in e["name"] for k in ("PASSWORD", "SECRET", "MONGO_URI"))
            if secretish and "secretKeyRef" not in e.get("valueFrom", {}):
                bad.append(f"{name}: {e['name']} not from a Secret")
    return bad


def check_networking(docs):
    bad = []
    s = services(docs)
    for name in APPS + DATABASES:
        if name == "analytics":
            continue  # batch job, no port, like compose
        if name not in s:
            bad.append(f"no Service for {name}")
            continue
        want = "LoadBalancer" if name in PUBLIC else "ClusterIP"
        got = s[name]["spec"].get("type", "ClusterIP")
        if got != want:
            bad.append(f"{name}: Service type {got}, want {want}")
    return bad


def check_analytics_single(docs):
    a = workloads(docs).get("analytics", {})
    return [] if a.get("spec", {}).get("replicas") == 1 else ["analytics must run exactly 1 replica"]


CHECKS = [check_workloads_exist, check_resources_and_probes, check_persistence,
          check_env_matches_compose, check_secrets_not_inline, check_networking,
          check_analytics_single]


@pytest.fixture(scope="module")
def docs():
    return render()


@pytest.mark.parametrize("check", CHECKS, ids=lambda c: c.__name__)
def test_rendered_manifests_pass(docs, check):
    assert check(docs) == []


# --- Mutation tests: each check must catch the break it exists for. ---

def _mutate(docs, fn):
    d = copy.deepcopy(docs)
    fn(workloads(d), services(d))
    return d


MUTATIONS = {
    check_workloads_exist: lambda w, s: w["auth"]["metadata"].update(name="gone"),
    check_resources_and_probes: lambda w, s: container(w["auth"]).pop("readinessProbe"),
    check_persistence: lambda w, s: w["mysql"]["spec"].pop("volumeClaimTemplates"),
    check_env_matches_compose: lambda w, s: container(w["enterdata"])["env"].pop(),
    check_secrets_not_inline: lambda w, s: container(w["auth"])["env"].append(
        {"name": "JWT_SECRET", "value": "plain"}),
    check_networking: lambda w, s: s["mysql"]["spec"].update(type="LoadBalancer"),
    check_analytics_single: lambda w, s: w["analytics"]["spec"].update(replicas=3),
}


@pytest.mark.parametrize("check", CHECKS, ids=lambda c: c.__name__)
def test_check_catches_its_mutation(docs, check):
    assert check(_mutate(docs, MUTATIONS[check])) != []


def test_mysql_user_mismatch_is_caught(docs):
    def wrong_user(w, s):
        for e in container(w["auth"])["env"]:
            if e["name"] == "MYSQL_USER":
                e["value"] = "root"
    assert check_env_matches_compose(_mutate(docs, wrong_user)) != []
