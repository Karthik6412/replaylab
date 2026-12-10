-- Read-only check for the existing independently synthetic ReplayLab run.
-- Based on the current app.py aggregation. Verified in Lakebase by the owner.
-- This file verifies a persisted result. It does not rebuild the experiment.
BEGIN TRANSACTION READ ONLY;

-- Confirm that this is the four-row report for the intended experiment.
-- Expected per run: two executor rows and 11,820 deliveries.
SELECT
    fixture_set,
    count(*) AS executor_rows,
    count(DISTINCT run_id) AS run_count,
    min(deliveries_processed) AS min_deliveries,
    max(deliveries_processed) AS max_deliveries
FROM replaylab_v2.ingestion_verification_summary
GROUP BY fixture_set
ORDER BY fixture_set;

SELECT
    fixture_set,
    executor,
    histories_tested,
    passed,
    failed,
    eligibility_violations,
    hidden_state_failures
FROM replaylab_v2.ingestion_verification_summary
ORDER BY fixture_set, executor;

WITH summary AS (
    SELECT * FROM replaylab_v2.ingestion_verification_summary
), deliveries_by_run AS (
    -- The two executor rows share a run-level delivery count.
    SELECT run_id, max(deliveries_processed) AS deliveries
    FROM summary
    GROUP BY run_id
)
SELECT
    (SELECT count(DISTINCT sequence_id) FROM replaylab_v2.verification_results)
        AS logical_histories,
    (SELECT sum(deliveries) FROM deliveries_by_run) AS raw_deliveries,
    count(DISTINCT fixture_set) AS vendor_configurations,
    count(DISTINCT executor) AS executors,
    sum(histories_tested) AS persisted_state_checks,
    sum(failed) FILTER (WHERE executor = 'naive') AS naive_failures,
    sum(hidden_state_failures) FILTER (WHERE executor = 'naive') AS hidden_failures,
    sum(failed) FILTER (WHERE executor = 'safe') AS corrected_failures
FROM summary;

-- Inspect the reporting view definition without reading any base-table rows.
SELECT pg_get_viewdef('replaylab_v2.ingestion_verification_summary'::regclass, true);

ROLLBACK;
