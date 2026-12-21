# HTTP metrics for backend services

This guide adds application-level HTTP metrics to the five Node.js services.
It assumes Prometheus/Grafana are already installed in AKS; it does not install
or reconfigure the Helm release.

## What is exposed

Each backend listens for Prometheus on a separate internal port, `9090`, at
`/metrics`. The normal application ports and health checks remain unchanged.
The metrics listener is not routed through the API Gateway or Ingress.

The metrics include:

- `http_server_requests_total`: completed HTTP requests, labeled by method,
  route template, and status.
- `http_server_request_duration_seconds_bucket`: request duration histogram
  for P50/P95/P99 calculations.
- `http_server_requests_in_progress`: current requests being handled.
- Node.js process/runtime metrics collected by `prom-client`.

The HTTP metrics cover `api-gateway`, `user-service`, `job-service`,
`application-service`, and `recommend-service`. They do not measure messages
processed by the RabbitMQ worker.

Route labels use Express route templates. Do not replace them with raw URLs,
user IDs, request IDs, or other unbounded values.

## 1. Build and push updated backend images

Build from the repository root so each Docker build context contains that
service's `package.json` and source:

```bash
az acr login --name tttnsupervisionacr

ACR=tttnsupervisionacr.azurecr.io
for service in api-gateway user-service job-service application-service recommend-service; do
  docker build \
    -f "Infrastructure/Docker-file/${service}.Dockerfile" \
    -t "${ACR}/${service}:latest" \
    "Web/backend/${service}"
  docker push "${ACR}/${service}:latest"
done
```

The deployment manifests currently use the `latest` tag with
`imagePullPolicy: Always`. If your cluster uses different image names or tags,
update the build commands and Deployment manifests consistently.

## 2. Update the Kubernetes Services and Deployments

The application still listens on its existing HTTP port. The manifests add a
separate named `metrics` port on `9090` and a ClusterIP Service port for
Prometheus:

```bash
kubectl apply -f Infrastructure/k8s/service.yaml
kubectl apply -f Infrastructure/k8s/deployment.yaml

for service in api-gateway user-service job-service application-service recommend-service; do
  kubectl rollout restart "deployment/${service}" -n supervision-dev
  kubectl rollout status "deployment/${service}" -n supervision-dev
done
```

Apply the narrowly scoped rule that permits only Prometheus in the
`monitoring` namespace to reach backend Pods on TCP `9090`:

```bash
kubectl apply -f Infrastructure/k8s/backend-metrics-networkpolicy.yaml
```

If Prometheus is installed in another namespace, update the namespace selector
before applying the policy. If another system manages NetworkPolicy, add the
equivalent restricted rule there.

Confirm the Service endpoints include the metrics port:

```bash
kubectl get svc -n supervision-dev
kubectl get endpointslice -n supervision-dev \
  -l kubernetes.io/service-name=user-service
```

## 3. Configure Prometheus to discover the ServiceMonitor

The repository includes `Monitoring/backend-servicemonitor.yaml`. Before
applying it, check which Prometheus resource and ServiceMonitor labels the
existing Helm release selects:

```bash
kubectl get prometheus -A \
  -o custom-columns=NS:.metadata.namespace,NAME:.metadata.name,SELECTOR:.spec.serviceMonitorSelector.matchLabels
kubectl get prometheus -A
```

Inspect the selected Prometheus resource if needed:

```bash
kubectl get prometheus -n <prometheus-namespace> <prometheus-resource-name> -o yaml
```

Make the `metadata.labels` in
`Monitoring/backend-servicemonitor.yaml` satisfy that resource's
`spec.serviceMonitorSelector.matchLabels`. In particular, replace
`REPLACE_WITH_PROMETHEUS_RELEASE` with the actual required release label; do
not assume it is `kube-prometheus-stack`. Confirm
`spec.serviceMonitorNamespaceSelector` also includes `supervision-dev`.

Then apply the monitor:

```bash
kubectl get crd servicemonitors.monitoring.coreos.com
kubectl apply -f Monitoring/backend-servicemonitor.yaml
kubectl get servicemonitor backend-services -n supervision-dev
```

If the CRD is absent, the installed Prometheus does not support
ServiceMonitor; use the scrape-configuration mechanism already managed by that
Prometheus installation instead.

## 4. Verify a backend endpoint and Prometheus scrape

Use port-forward to verify metrics without exposing the endpoint publicly:

```bash
kubectl port-forward -n supervision-dev svc/user-service 19090:9090
```

In another terminal:

```bash
curl -fsS http://127.0.0.1:19090/metrics | grep -E '^# (HELP|TYPE) http_server_|^http_server_'
```

Repeat with `api-gateway`, `job-service`, `application-service`, or
`recommend-service` to check another backend. For each service, Prometheus
**Status → Targets** should show the `backend-services` endpoints as `UP`.
If a target is `DOWN`, check the Prometheus selector and namespace selector,
ServiceMonitor labels, Service endpoints, NetworkPolicy, and port `9090`.

Send a few requests through the normal application endpoints, then query the
metric names exposed by `/metrics`:

**Requests per second**

```promql
sum by (service, namespace) (
  rate(http_server_requests_total[5m])
)
```

**HTTP 5xx percentage**

```promql
100 *
sum(rate(http_server_requests_total{status=~"5.."}[5m]))
/
clamp_min(sum(rate(http_server_requests_total[5m])), 0.001)
```

**P95 request duration**

```promql
histogram_quantile(
  0.95,
  sum by (service, le) (
    rate(http_server_request_duration_seconds_bucket[5m])
  )
)
```

Prometheus Operator normally adds `service` and `namespace` target labels. If
your installation uses different labels, inspect the series in Prometheus and
adjust the `by (...)` clauses. A query can be empty until the service has
received requests and Prometheus has completed a scrape.
