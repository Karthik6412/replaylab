-- ReplayLab synthetic-only offline reconstruction from the original SQL walkthrough.
-- Run A+B and then C+B. The A+B run uses the original fixtures. The migration marks it A+B before C+B runs.
-- Use in a fresh database dedicated to this experiment.

DO $$
DECLARE

    v_run_id UUID := gen_random_uuid();

    v_sequence RECORD;
    v_fixture RECORD;

    v_mode TEXT;
    v_event_id TEXT;

    v_histories INTEGER := 0;
    v_deliveries INTEGER := 0;

BEGIN

    INSERT INTO replaylab_v2.ingestion_runs (
        run_id
    )
    VALUES (v_run_id);

    -- Iterate through both ingestion implementations.
    FOREACH v_mode IN ARRAY ARRAY['naive', 'safe']
    LOOP

        -- Execute every generated history independently.
        FOR v_sequence IN

            SELECT sequence_id, event_ids
            FROM replaylab_v2.event_sequences
            ORDER BY depth, sequence_id

        LOOP

            -- Deliver each raw event in sequence.
            FOREACH v_event_id IN ARRAY v_sequence.event_ids
            LOOP

                SELECT *
                INTO STRICT v_fixture
                FROM replaylab_v2.raw_event_fixtures
                WHERE event_id = v_event_id;

                -- Invoke the actual transactional write path.
                PERFORM replaylab_v2.ingest_event(
                    v_run_id,
                    v_sequence.sequence_id,
                    v_mode,
                    v_fixture.source_id,
                    v_fixture.payload
                );

                v_deliveries := v_deliveries + 1;

            END LOOP;

            v_histories := v_histories + 1;

        END LOOP;

    END LOOP;

    UPDATE replaylab_v2.ingestion_runs
    SET
        completed_at = clock_timestamp(),
        histories_tested = v_histories,
        deliveries_processed = v_deliveries
    WHERE run_id = v_run_id;

    RAISE NOTICE
        'Run % completed: % histories, % deliveries',
        v_run_id,
        v_histories,
        v_deliveries;

END;
$$;

INSERT INTO replaylab_v2.source_contracts
VALUES (
    'vendor_c',
    'Independent Preference Provider',

    '{
        "operation": "preference_event",
        "version": "event_revision"
    }'::jsonb,

    '{
        "GRANTED": "subscribe",
        "WITHDRAWN": "revoke",
        "DO_NOT_CONTACT": "exclude"
    }'::jsonb,

    ARRAY['subscribe', 'revoke', 'exclude']
)
ON CONFLICT (source_id) DO NOTHING;

ALTER TABLE replaylab_v2.ingestion_runs
ADD COLUMN IF NOT EXISTS fixture_set TEXT
NOT NULL DEFAULT 'vendors_a_b';

DO $$
DECLARE

    v_run_id UUID := gen_random_uuid();

    v_sequence RECORD;
    v_fixture RECORD;

    v_mode TEXT;
    v_event_id TEXT;

    v_histories INTEGER := 0;
    v_deliveries INTEGER := 0;

BEGIN

    INSERT INTO replaylab_v2.ingestion_runs (
        run_id,
        fixture_set
    )
    VALUES (
        v_run_id,
        'vendors_c_b'
    );

    FOREACH v_mode IN ARRAY ARRAY['naive', 'safe']
    LOOP

        FOR v_sequence IN

            SELECT sequence_id, event_ids
            FROM replaylab_v2.event_sequences
            ORDER BY depth, sequence_id

        LOOP

            FOREACH v_event_id IN ARRAY v_sequence.event_ids
            LOOP

                -- Substitute Vendor C's raw payloads
                -- without changing the ingestion engine.

                SELECT
                    CASE
                        WHEN replacement.payload IS NOT NULL
                            THEN 'vendor_c'
                        ELSE original.source_id
                    END AS source_id,

                    COALESCE(
                        replacement.payload,
                        original.payload
                    ) AS payload

                INTO STRICT v_fixture

                FROM replaylab_v2.raw_event_fixtures original

                LEFT JOIN (
                    VALUES
                    (
                        'E01',
                        '{"preference_event":"GRANTED",
                          "event_revision":1}'::jsonb
                    ),
                    (
                        'E02',
                        '{"preference_event":"WITHDRAWN",
                          "event_revision":2}'::jsonb
                    ),
                    (
                        'E03',
                        '{"preference_event":"GRANTED",
                          "event_revision":3}'::jsonb
                    ),
                    (
                        'E05',
                        '{"preference_event":"DO_NOT_CONTACT",
                          "event_revision":2}'::jsonb
                    )
                ) AS replacement(event_id, payload)

                ON replacement.event_id = original.event_id

                WHERE original.event_id = v_event_id;

                -- Existing ingestion function: unchanged.

                PERFORM replaylab_v2.ingest_event(
                    v_run_id,
                    v_sequence.sequence_id,
                    v_mode,
                    v_fixture.source_id,
                    v_fixture.payload
                );

                v_deliveries := v_deliveries + 1;

            END LOOP;

            v_histories := v_histories + 1;

        END LOOP;

    END LOOP;

    UPDATE replaylab_v2.ingestion_runs
    SET
        completed_at = clock_timestamp(),
        histories_tested = v_histories,
        deliveries_processed = v_deliveries
    WHERE run_id = v_run_id;

    RAISE NOTICE
        'Vendor C verification completed: % histories, % deliveries',
        v_histories,
        v_deliveries;

END;
$$;
