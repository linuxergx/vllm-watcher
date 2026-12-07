-- Retention helper (PRD: aggregates kept longer; DB KEEP=180 already in ddl.sql)
-- TDengine 3.x stream into tagged stable: partition columns must supply TAGS.

USE vllm_monitor;

-- Recreate 1d stable without tags if stream mapping is painful (lab-friendly).
CREATE STABLE IF NOT EXISTS vllm_metrics_1d_flat (
  ts TIMESTAMP,
  metric_name NCHAR(128),
  instance_id NCHAR(128),
  model_name NCHAR(128),
  cluster_id NCHAR(64),
  avg_value DOUBLE,
  max_value DOUBLE,
  min_value DOUBLE,
  sample_count BIGINT
);

CREATE STREAM IF NOT EXISTS s_vllm_metrics_1d
INTO vllm_metrics_1d_flat
AS SELECT
  _wstart AS ts,
  metric_name,
  LAST(instance_id) AS instance_id,
  LAST(model_name) AS model_name,
  LAST(cluster_id) AS cluster_id,
  AVG(metric_value) AS avg_value,
  MAX(metric_value) AS max_value,
  MIN(metric_value) AS min_value,
  COUNT(*) AS sample_count
FROM vllm_metrics
PARTITION BY tbname, metric_name
INTERVAL(1d);
