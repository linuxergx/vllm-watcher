-- vLLM Xinchuang Monitor - TDengine DDL
-- Database & Super Table for Prometheus-scraped vLLM metrics

CREATE DATABASE IF NOT EXISTS vllm_monitor
  KEEP 180
  DURATION 10d
  BUFFER 64
  PRECISION 'ms';

USE vllm_monitor;

-- Gauge / Counter style metrics (one row per scrape sample)
CREATE STABLE IF NOT EXISTS vllm_metrics (
  ts TIMESTAMP,
  metric_name NCHAR(128),
  metric_value DOUBLE,
  metric_type NCHAR(16),
  labels NCHAR(512)
) TAGS (
  cluster_id NCHAR(64),
  instance_id NCHAR(128),
  model_name NCHAR(128)
);

-- Histogram bucket samples (TTFT / TPOT etc.)
CREATE STABLE IF NOT EXISTS vllm_histograms (
  ts TIMESTAMP,
  metric_name NCHAR(128),
  le NCHAR(32),
  bucket_count DOUBLE,
  labels NCHAR(512)
) TAGS (
  cluster_id NCHAR(64),
  instance_id NCHAR(128),
  model_name NCHAR(128)
);

-- Pre-aggregated daily rollup view helper (for BI / FineBI)
-- Retention: raw 30d via stream/downsample; keep 180d for aggregates.
CREATE STABLE IF NOT EXISTS vllm_metrics_1d (
  ts TIMESTAMP,
  metric_name NCHAR(128),
  avg_value DOUBLE,
  max_value DOUBLE,
  min_value DOUBLE,
  sample_count BIGINT
) TAGS (
  cluster_id NCHAR(64),
  instance_id NCHAR(128),
  model_name NCHAR(128)
);

-- Optional stream for daily downsample (TDengine 3.x)
-- CREATE STREAM IF NOT EXISTS s_vllm_metrics_1d
-- INTO vllm_metrics_1d
-- AS SELECT _wstart AS ts, metric_name,
--           AVG(metric_value) AS avg_value,
--           MAX(metric_value) AS max_value,
--           MIN(metric_value) AS min_value,
--           COUNT(*) AS sample_count
--    FROM vllm_metrics
--    PARTITION BY tbname, metric_name
--    INTERVAL(1d);
