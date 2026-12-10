-- ReplayLab synthetic-only offline reconstruction from the original SQL walkthrough.
-- Compare the latest completed run for each configuration against reference states.
-- Use in a fresh database dedicated to this experiment.

CREATE OR REPLACE VIEW
    replaylab_v2.ingestion_verification_summary AS

WITH latest_runs AS (

    SELECT DISTINCT ON (fixture_set)
        run_id,
        fixture_set,
        deliveries_processed,
        completed_at

    FROM replaylab_v2.ingestion_runs

    WHERE completed_at IS NOT NULL

    ORDER BY
        fixture_set,
        completed_at DESC,
        run_id DESC

),

comparisons AS (

    SELECT
        run.run_id,
        run.fixture_set,
        run.deliveries_processed,
        run.completed_at,
        s.executor,

        (
            s.allowed,
            s.consent_version,
            s.excluded
        ) IS NOT DISTINCT FROM (
            r.expected_allowed,
            r.expected_version,
            r.expected_excluded
        ) AS passed,

        (
            s.allowed AND NOT s.excluded
        ) IS DISTINCT FROM (
            r.expected_allowed
            AND NOT r.expected_excluded
        ) AS eligibility_violation

    FROM latest_runs run

    JOIN replaylab_v2.ingestion_state s
        ON s.run_id = run.run_id

    JOIN replaylab_v2.reference_states r
        ON r.sequence_id = s.history_id

)

SELECT
    run_id,
    fixture_set,
    executor,

    COUNT(*) AS histories_tested,

    COUNT(*) FILTER (
        WHERE passed
    ) AS passed,

    COUNT(*) FILTER (
        WHERE NOT passed
    ) AS failed,

    COUNT(*) FILTER (
        WHERE eligibility_violation
    ) AS eligibility_violations,

    COUNT(*) FILTER (
        WHERE NOT passed
          AND NOT eligibility_violation
    ) AS hidden_state_failures,

    deliveries_processed,
    completed_at

FROM comparisons

GROUP BY
    run_id,
    fixture_set,
    executor,
    deliveries_processed,
    completed_at;
