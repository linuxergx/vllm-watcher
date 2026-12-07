-- Period / report rollups for monthly-quarterly BI + optional TUI report mode.
-- Raw scrape data stays in vllm_metrics; this stable holds daily pre-aggregates.
-- The CLI also computes 7d/30d/90d summaries on the fly from raw counters/gauges.

USE vllm_monitor;

-- One row per instance per calendar day (report-oriented facts).
CREATE STABLE IF NOT EXISTS vllm_report_daily (
  ts TIMESTAMP,                 -- day start
  prompt_tokens DOUBLE,         -- Δ counter that day
  gen_tokens DOUBLE,
  success_total DOUBLE,         -- Δ request_success_total (deduped by finished_reason)
  avg_waiting DOUBLE,
  max_waiting DOUBLE,
  avg_running DOUBLE,
  max_running DOUBLE,
  avg_cache_perc DOUBLE,
  max_cache_perc DOUBLE,
  avg_ttft_s DOUBLE,
  max_ttft_s DOUBLE,
  avg_tpot_s DOUBLE,
  max_tpot_s DOUBLE,
  avg_e2e_s DOUBLE,
  max_e2e_s DOUBLE,
  sat_scrape_pct DOUBLE,        -- % scrapes with waiting>0
  sample_count BIGINT,
  success_stop DOUBLE,
  success_length DOUBLE,
  success_abort DOUBLE,
  success_rate_pct DOUBLE,      -- stop / total * 100
  p50_ttft_s DOUBLE,
  p95_ttft_s DOUBLE,
  p99_ttft_s DOUBLE,
  p50_tpot_s DOUBLE,
  p95_tpot_s DOUBLE,
  p99_tpot_s DOUBLE,
  p50_e2e_s DOUBLE,
  p95_e2e_s DOUBLE,
  p99_e2e_s DOUBLE
) TAGS (
  cluster_id NCHAR(64),
  instance_id NCHAR(128),
  model_name NCHAR(128)
);

-- Upgrade existing stables (idempotent; ignore errors if column exists):
-- ALTER STABLE vllm_report_daily ADD COLUMN success_stop DOUBLE;
-- ALTER STABLE vllm_report_daily ADD COLUMN p95_ttft_s DOUBLE;
-- ... (agent EnsureReportSchema applies all adds)

-- Example FineBI / ad-hoc: month rollup from tagged daily table
-- SELECT instance_id, model_name,
--        SUM(prompt_tokens) AS prompt_tokens,
--        SUM(gen_tokens) AS gen_tokens,
--        SUM(success_total) AS success_total,
--        AVG(avg_ttft_s) AS avg_ttft_s,
--        MAX(max_waiting) AS max_waiting,
--        MAX(max_cache_perc) AS max_cache_perc
-- FROM vllm_report_daily
-- WHERE ts >= NOW - 30d
-- GROUP BY instance_id, model_name;

-- Optional: nightly job / script fills vllm_report_daily via INSERT SELECT.
-- Streams cannot easily express counter deltas + multi-metric joins in one INTERVAL,
-- so prefer agent cron or `vllm-cli report --materialize` (see store/report.go).
