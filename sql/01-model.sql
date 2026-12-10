-- ReplayLab synthetic-only offline reconstruction from the original SQL walkthrough.
-- Build the canonical catalog, bounded histories, model transitions, reference states, and counterexample views.
-- Use in a fresh database dedicated to this experiment.

CREATE SCHEMA IF NOT EXISTS replaylab_v2;

CREATE TABLE IF NOT EXISTS replaylab_v2.event_catalog (
    event_id TEXT PRIMARY KEY,
    operation TEXT NOT NULL,
    source_version INTEGER NOT NULL,
    authorized BOOLEAN NOT NULL,
    new_allowed BOOLEAN,
    description TEXT NOT NULL
);

INSERT INTO replaylab_v2.event_catalog
VALUES
    ('E01', 'subscribe', 1, TRUE, TRUE,
     'Historical subscription delivery'),

    ('E02', 'revoke', 2, TRUE, FALSE,
     'Consumer revokes consent'),

    ('E03', 'subscribe', 3, TRUE, TRUE,
     'Authorized re-consent'),

    ('E04', 'subscribe', 4, FALSE, TRUE,
     'Unauthorized subscription update'),

    ('E05', 'exclude', 2, TRUE, NULL,
     'Global exclusion'),

    ('E06', 'revoke', 4, TRUE, FALSE,
     'Newer revocation')

ON CONFLICT (event_id) DO NOTHING;

SELECT *
FROM replaylab_v2.event_catalog
ORDER BY event_id;

CREATE OR REPLACE VIEW replaylab_v2.event_sequences AS

WITH RECURSIVE sequences AS (

    SELECT
        ARRAY[event_id] AS event_ids,
        1 AS depth
    FROM replaylab_v2.event_catalog

    UNION ALL

    SELECT
        array_append(s.event_ids, e.event_id),
        s.depth + 1
    FROM sequences s
    CROSS JOIN replaylab_v2.event_catalog e
    WHERE s.depth < 4

)

SELECT
    array_to_string(event_ids, '-') AS sequence_id,
    event_ids,
    depth
FROM sequences;

CREATE OR REPLACE FUNCTION replaylab_v2.apply_event(
    p_executor TEXT,
    p_allowed BOOLEAN,
    p_version INTEGER,
    p_excluded BOOLEAN,
    p_operation TEXT,
    p_event_version INTEGER,
    p_authorized BOOLEAN,
    p_new_allowed BOOLEAN
)
RETURNS TABLE (
    allowed BOOLEAN,
    consent_version INTEGER,
    excluded BOOLEAN
)
LANGUAGE SQL
IMMUTABLE
AS $$
    SELECT

        CASE
            WHEN p_operation = 'exclude'
                THEN p_allowed

            WHEN p_executor = 'safe'
                AND (
                    NOT p_authorized
                    OR p_event_version <= p_version
                )
                THEN p_allowed

            ELSE p_new_allowed
        END,

        CASE
            WHEN p_operation = 'exclude'
                THEN p_version

            WHEN p_executor = 'safe'
                AND (
                    NOT p_authorized
                    OR p_event_version <= p_version
                )
                THEN p_version

            ELSE p_event_version
        END,

        CASE
            WHEN p_executor = 'safe'
                AND NOT p_authorized
                THEN p_excluded

            WHEN p_operation = 'exclude'
                THEN TRUE

            WHEN p_executor = 'naive'
                AND p_new_allowed IS TRUE
                THEN FALSE

            ELSE p_excluded
        END;
$$;

CREATE OR REPLACE VIEW replaylab_v2.reference_states AS

SELECT
    s.sequence_id,
    s.event_ids,
    s.depth,

    COALESCE(latest.new_allowed, TRUE)
        AS expected_allowed,

    COALESCE(latest.source_version, 1)
        AS expected_version,

    EXISTS (
        SELECT 1
        FROM unnest(s.event_ids) AS u(event_id)
        JOIN replaylab_v2.event_catalog e
            ON e.event_id = u.event_id
        WHERE e.operation = 'exclude'
          AND e.authorized IS TRUE
    ) AS expected_excluded

FROM replaylab_v2.event_sequences s

LEFT JOIN LATERAL (
    SELECT
        e.new_allowed,
        e.source_version
    FROM unnest(s.event_ids) AS u(event_id)
    JOIN replaylab_v2.event_catalog e
        ON e.event_id = u.event_id
    WHERE e.authorized IS TRUE
      AND e.operation <> 'exclude'
      AND e.source_version > 1
    ORDER BY e.source_version DESC
    LIMIT 1
) latest ON TRUE;

CREATE OR REPLACE VIEW replaylab_v2.execution_states AS

WITH RECURSIVE execution AS (

    SELECT
        mode.executor,
        ARRAY[]::TEXT[] AS event_ids,
        0 AS depth,
        TRUE AS allowed,
        1 AS consent_version,
        FALSE AS excluded

    FROM (
        VALUES ('naive'), ('safe')
    ) AS mode(executor)

    UNION ALL

    SELECT
        x.executor,
        array_append(x.event_ids, e.event_id),
        x.depth + 1,
        result.allowed,
        result.consent_version,
        result.excluded

    FROM execution x

    CROSS JOIN replaylab_v2.event_catalog e

    CROSS JOIN LATERAL replaylab_v2.apply_event(
        x.executor,
        x.allowed,
        x.consent_version,
        x.excluded,
        e.operation,
        e.source_version,
        e.authorized,
        e.new_allowed
    ) result

    WHERE x.depth < 4

)

SELECT
    executor,
    array_to_string(event_ids, '-') AS sequence_id,
    event_ids,
    depth,
    allowed AS observed_allowed,
    consent_version AS observed_version,
    excluded AS observed_excluded,
    allowed AND NOT excluded AS observed_eligible

FROM execution
WHERE depth > 0;

CREATE OR REPLACE VIEW replaylab_v2.verification_results AS

SELECT
    x.executor,
    x.sequence_id,
    x.event_ids,
    x.depth,

    r.expected_allowed,
    x.observed_allowed,

    r.expected_version,
    x.observed_version,

    r.expected_excluded,
    x.observed_excluded,

    r.expected_allowed AND NOT r.expected_excluded
        AS expected_eligible,

    x.observed_eligible,

    x.observed_allowed IS DISTINCT FROM r.expected_allowed
        AS consent_violation,

    x.observed_version IS DISTINCT FROM r.expected_version
        AS version_violation,

    x.observed_excluded IS DISTINCT FROM r.expected_excluded
        AS exclusion_violation,

    x.observed_eligible IS DISTINCT FROM
        (r.expected_allowed AND NOT r.expected_excluded)
        AS eligibility_violation,

    (
        x.observed_allowed IS NOT DISTINCT FROM r.expected_allowed
        AND x.observed_version IS NOT DISTINCT FROM r.expected_version
        AND x.observed_excluded IS NOT DISTINCT FROM r.expected_excluded
    ) AS passed

FROM replaylab_v2.execution_states x

JOIN replaylab_v2.reference_states r
    ON x.sequence_id = r.sequence_id;

CREATE OR REPLACE VIEW replaylab_v2.shortest_counterexamples AS

WITH violations AS (

    SELECT
        v.*,
        failure.invariant

    FROM replaylab_v2.verification_results v

    CROSS JOIN LATERAL (
        VALUES
            ('CONSENT_STATE', v.consent_violation),
            ('VERSION_ORDERING', v.version_violation),
            ('GLOBAL_EXCLUSION', v.exclusion_violation),
            ('ELIGIBILITY', v.eligibility_violation),
            (
                'UNSAFE_ELIGIBILITY',
                v.observed_eligible
                AND NOT v.expected_eligible
            )
    ) AS failure(invariant, violated)

    WHERE failure.violated IS TRUE

),

ranked AS (

    SELECT
        *,
        ROW_NUMBER() OVER (
            PARTITION BY executor, invariant
            ORDER BY depth, sequence_id
        ) AS failure_rank

    FROM violations

)

SELECT *
FROM ranked
WHERE failure_rank = 1;

CREATE OR REPLACE VIEW replaylab_v2.counterexample_timelines AS

SELECT
    c.invariant,
    c.sequence_id AS counterexample_id,
    v.executor,
    g.step,
    e.event_id,
    e.operation,
    e.source_version AS event_version,
    e.authorized,

    v.expected_allowed,
    v.observed_allowed,

    v.expected_version,
    v.observed_version,

    v.expected_excluded,
    v.observed_excluded,

    v.expected_eligible,
    v.observed_eligible,

    v.passed

FROM replaylab_v2.shortest_counterexamples c

CROSS JOIN LATERAL
    generate_series(1, c.depth) AS g(step)

JOIN replaylab_v2.event_catalog e
    ON e.event_id = c.event_ids[g.step]

JOIN replaylab_v2.verification_results v
    ON v.event_ids = c.event_ids[1:g.step];
