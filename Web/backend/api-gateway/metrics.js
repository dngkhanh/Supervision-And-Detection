import express from "express";
import { Counter, Gauge, collectDefaultMetrics, Histogram, Registry } from "prom-client";

const register = new Registry();

collectDefaultMetrics({ register });

const requestsTotal = new Counter({
  name: "http_server_requests_total",
  help: "Total HTTP requests handled by the service",
  labelNames: ["method", "route", "status"],
  registers: [register],
});

const requestDuration = new Histogram({
  name: "http_server_request_duration_seconds",
  help: "HTTP request duration in seconds",
  labelNames: ["method", "route", "status"],
  buckets: [0.005, 0.01, 0.025, 0.05, 0.1, 0.25, 0.5, 1, 2.5, 5, 10],
  registers: [register],
});

const requestsInProgress = new Gauge({
  name: "http_server_requests_in_progress",
  help: "Current number of HTTP requests being handled",
  registers: [register],
});

function getRouteLabel(req) {
  const routePath = req.route?.path;
  if (typeof routePath === "string") {
    return `${req.baseUrl}${routePath}` || "/";
  }
  if (["/user", "/job", "/application", "/recommend"].includes(req.baseUrl)) {
    return req.baseUrl;
  }
  return "unmatched";
}

export function registerHttpMetrics(app) {
  app.use((req, res, next) => {
    const start = process.hrtime.bigint();
    const labels = () => ({
      method: req.method,
      route: getRouteLabel(req),
      status: String(res.statusCode),
    });

    requestsInProgress.inc();
    let active = true;
    const finish = () => {
      if (!active) return;
      active = false;
      requestsInProgress.dec();
    };

    res.once("finish", () => {
      const requestLabels = labels();
      requestsTotal.inc(requestLabels);
      requestDuration.observe(
        requestLabels,
        Number(process.hrtime.bigint() - start) / 1e9,
      );
      finish();
    });
    res.once("close", finish);
    next();
  });

  const metricsApp = express();
  metricsApp.get("/metrics", async (_req, res) => {
    res.set("Content-Type", register.contentType);
    res.end(await register.metrics());
  });

  const metricsServer = metricsApp.listen(9090);
  metricsServer.on("listening", () => {
    console.log("Backend metrics listening on port 9090");
  });
  return metricsServer;
}
