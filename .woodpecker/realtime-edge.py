"""Centrifugo's way in from outside, as rendered: its WebSocket path and nothing else. The admin UI, the server API and
/metrics share its one port, so the gateway's route and the mesh's policy must each name the path; and a browser gets in at
all (from 2026-04-25 to 2026-12-11 none did: the policy named a namespace no gateway runs in, and Centrifugo had no
allowed origin).

usage: realtime-edge.py <the centrifugo AuthorizationPolicy, from its name on> <the schnappy-realtime render>
  exit 1, each fault said
"""
import sys

import yaml

PATH = "/connection/websocket"
GATEWAY = "cluster.local/ns/schnappy-infra/sa/schnappy-infra-gateway-istio"


def sources(rule):
    return [f.get("source") or {} for f in rule.get("from") or [{}]]


def policy_faults(spec):
    if spec.get("action") != "ALLOW":
        yield f"the policy's action is {spec.get('action')}, not ALLOW"
    let_in = False
    for rule in spec.get("rules") or []:
        for source in sources(rule):
            if set(source) != {"principals"}:
                yield f"a rule admits by more than principals: {source}"
            elif any("*" in p for p in source["principals"]):
                yield f"a rule admits any principal: {source}"
        if not any(GATEWAY in (s.get("principals") or []) for s in sources(rule)):
            continue
        let_in = True
        if rule.get("to") != [{"operation": {"ports": ["8000"], "paths": [PATH]}}]:
            yield f"the gateway reaches more than {PATH}, or not it: {rule.get('to')}"
    if not let_in:
        yield f"no rule admits the gateway ({GATEWAY}): every browser gets 403"


def route_faults(route):
    for rule in route["spec"]["rules"]:
        for match in rule.get("matches") or [{}]:
            path = match.get("path") or {}
            if path.get("type") != "Exact" or not str(path.get("value", "")).endswith(PATH):
                yield f"the route takes {path or 'every path'}, not {PATH} alone"
        for rewrite in [f["urlRewrite"]["path"] for f in rule.get("filters") or [] if f["type"] == "URLRewrite"]:
            if rewrite != {"type": "ReplaceFullPath", "replaceFullPath": PATH}:
                yield f"the route rewrites to {rewrite}"


def main():
    text = open(sys.argv[1]).read()
    policy = yaml.safe_load(text[text.index("\nspec:") + 1:])["spec"]
    docs = [d for d in yaml.safe_load_all(open(sys.argv[2])) if d]
    routes = [d for d in docs if d["kind"] == "HTTPRoute"]
    configs = [yaml.safe_load(d["data"]["config.yaml"]) for d in docs if d["kind"] == "ConfigMap" and "config.yaml" in d.get("data", {})]
    faults = list(policy_faults(policy)) + [f for r in routes for f in route_faults(r)]
    if len(routes) != 1 or len(configs) != 1:
        faults.append(f"read {len(routes)} route(s) and {len(configs)} config(s), one of each wanted")
    for config in configs:
        origins = config["client"].get("allowed_origins")
        if origins != ["https://app.example"]:
            faults.append(f"the pages let in are {origins}, not the app's own alone")
        # its own HS256 key: without `enabled` the connection token's settings judge admin's tokens, and refuse them all
        if config["client"].get("subscription_token") != {"enabled": True}:
            faults.append(f"admin's subscription tokens are not checked by their own key: {config['client'].get('subscription_token')}")
    for fault in faults:
        print("realtime-edge:", fault)
    sys.exit(1 if faults else 0)


main()
