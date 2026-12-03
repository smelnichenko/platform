# LanOnlyHostReachable

**Severity:** critical · **For:** 5m

## What fired

The blackbox exporter (a pod, so outside `gatewayLanOnly.allowedCidrs`) requested
`$labels.instance` - a LAN-only host, or a LAN-only path on a public host - through the gateway and
did **not** get the gateway's own refusal (403 with the body `RBAC: access denied`), or the probe stopped
reporting.

## Impact

`alerts`, `prometheus`, `hubble`, `reports` and `runbooks.pmon.dev` have no login. The router
forwards public :443 to the gateway and the Host header is the caller's choice, so without the
policy anyone on the internet can create Alertmanager silences, query Prometheus, or read Hubble
flows. A 200 here means the host is open; a 404/5xx/timeout means the gateway or route is broken.

LAN-only paths on public hosts: every API root's docs (`/api-docs`, `/swagger-ui`; served without a login)
and masi's MCP endpoint (`/api/masi/mcp`, infra's `gatewayLanOnly.paths`). The MCP endpoint has a login,
but its tokens are meant to reach it from the home network alone: a 401 or 405 there means masi answered
an outside caller.

## First steps

```bash
kubectl -n schnappy-infra get authorizationpolicy   # -gateway-lan-only (hosts), -gateway-docs-lan-only, -gateway-paths-lan-only
kubectl -n schnappy-infra get authorizationpolicy schnappy-infra-gateway-lan-only -o yaml   # or the one the instance's path names
kubectl -n schnappy-infra get svc schnappy-infra-gateway-istio -o jsonpath='{.spec.externalTrafficPolicy}'
curl -s -o /dev/null -w '%{http_code}\n' https://alerts.pmon.dev/-/ready   # a host, from the LAN: expect 200
curl -s -o /dev/null -w '%{http_code}\n' https://pmon.dev/api/masi/mcp    # masi's MCP path, from the LAN: expect 401 (masi, no token)
```

## Common causes

| Symptom | Cause |
|---|---|
| Probe gets 200 | policy missing (mesh values/app pruned it) or its selector no longer matches the gateway pods |
| Probe gets 200, policy present | client IPs SNATed: the gateway pods on a node that does not own 192.168.11.2 (with `externalTrafficPolicy: Cluster` a second node SNATs an outside client to its own LAN address), or the Service lost its options - `kubectl -n schnappy-infra get svc schnappy-infra-gateway-istio -o jsonpath='{.spec.externalIPs} {.spec.externalTrafficPolicy}'` must say the LAN address and `Cluster`; the ConfigMap `schnappy-infra-gateway-options` must be there; istiod's log names a `parametersRef` it could not read |
| Probe gets 401 or 405 on a path | its policy is missing, or no longer lists the path (`gatewayLanOnly.paths` in infra's schnappy-infra-mesh values; the docs prefixes come from the chart's `apiRoots`) - the service answered. A docs path on test answers 200 instead (the docs are served there): the 200 row |
| Probe gets 403 without `RBAC: access denied` | the service refused it itself (its own 403), not the gateway: the LAN-only rule for it is gone - the 200 and 401 rows |
| Only `https://pmon.dev/api/masi//mcp` fails (401), the plain path's probe passes | the mesh no longer merges slashes (infra's istiod `meshConfig.pathNormalization`, MERGE_SLASHES): the gateway passes the doubled slash on to masi, whose own firewall refuses it - not an exposure, but the setting is gone. Restore it (re-sync istio's app) |
| Probe gets 404 | route for that host removed — drop the URL from `prometheus.lanOnlyProbeUrls` |
| No series (`absent`) | blackbox exporter down or the Probe CR is gone |

## Fix

- Re-sync `schnappy-infra-mesh` (the policy, the Gateway and its options ConfigMap). Never force-sync or prune root.
- Until fixed, the fastest containment for a LAN-only host is deleting its HTTPRoute. Never for a path on a
  shared host: pmon.dev's routes carry the whole site. Restore the path's policy instead; for masi's MCP
  endpoint, `masi_mcp_client.enabled: false` in ops' `setup-keycloak-clients.yml` vars, then
  `task deploy:keycloak-clients`, stops its sign-ins and refreshes (access tokens already issued live up to
  300 s: masi checks them itself). Switching the client off in Keycloak's console is faster, but the next
  `deploy:keycloak-clients` switches it back on unless the var changed too.
- A path taken off on purpose: its probe URLs first (masi's MCP path has two: plain and with a doubled slash),
  then the path; with no path left the policy object stays live (the mesh apps never prune) until deleted by hand.

## Verification

- `probe_success{job="blackbox-lan-only"}` is 1 for every instance; alert clears within 5m.
- From the LAN a host still answers 200, and masi's MCP path 401 (masi's own answer without a token).
