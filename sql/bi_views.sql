-- BI / FineBI / SmartBI sample views for TDengine JDBC
USE vllm_monitor;

-- Daily token-ish proxy from throughput gauges (approx; prefer counters if available)
-- FineBI can query via taos-jdbcdriver.

-- Latest snapshot per instance
CREATE VIEW IF NOT EXISTS v_vllm_latest AS
SELECT LAST(ts) AS ts,
       metric_name,
       LAST(metric_value) AS metric_value,
       cluster_id, instance_id, model_name
FROM vllm_metrics
GROUP BY metric_name, cluster_id, instance_id, model_name;

-- Hourly average generation throughput
-- Note: TDengine view support varies by version; use as SQL template in BI if CREATE VIEW unsupported.
-- SELECT _wstart AS hour_ts, model_name, instance_id,
--        AVG(metric_value) AS avg_gen_tok_per_s
-- FROM vllm_metrics
-- WHERE metric_name='vllm:avg_generation_throughput_tok_per_s'
-- PARTITION BY model_name, instance_id
-- INTERVAL(1h);

-- Example FineBI SQL (paste in dataset):
-- SELECT ts, model_name, instance_id, metric_value AS gen_tok_per_s
-- FROM vllm_metrics
-- WHERE metric_name='vllm:avg_generation_throughput_tok_per_s'
--   AND ts >= NOW - 1d
-- ORDER BY ts;

-- ---- Period / monthly report (from vllm_report_daily, filled by agent or `vllm-cli report --materialize`) ----
-- Last 30 days rollup per instance:
-- SELECT instance_id, model_name,
--        SUM(prompt_tokens) AS prompt_tokens,
--        SUM(gen_tokens) AS gen_tokens,
--        SUM(success_total) AS success_total,
--        AVG(avg_ttft_s) AS avg_ttft_s,
--        MAX(max_ttft_s) AS max_ttft_s,
--        MAX(max_waiting) AS max_waiting,
--        MAX(max_cache_perc) AS max_cache_perc,
--        AVG(sat_scrape_pct) AS avg_saturation_pct
-- FROM vllm_report_daily
-- WHERE ts >= NOW - 30d
-- GROUP BY instance_id, model_name;

-- Live period summary without daily table: use `vllm-cli report --period 30d`
