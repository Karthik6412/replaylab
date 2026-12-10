-- ReplayLab synthetic-only offline reconstruction from the original SQL walkthrough.
-- Define source contracts, normalize vendor events, and set up transactional state and raw synthetic fixtures.
-- Use in a fresh database dedicated to this experiment.

CREATE TABLE IF NOT EXISTS replaylab_v2.source_contracts (
    source_id TEXT PRIMARY KEY,
    source_name TEXT NOT NULL,
    field_mapping JSONB NOT NULL,
    operation_mapping JSONB NOT NULL,
    authorized_operations TEXT[] NOT NULL
);

INSERT INTO replaylab_v2.source_contracts
VALUES
(
    'vendor_a',
    'Direct Consent Provider',
    '{
        "operation": "action",
        "version": "revision"
    }'::jsonb,
    '{
        "OPT_IN": "subscribe",
        "OPT_OUT": "revoke",
        "SUPPRESS": "exclude"
    }'::jsonb,
    ARRAY['subscribe', 'revoke', 'exclude']
),
(
    'vendor_b',
    'Third-Party Data Provider',
    '{
        "operation": "status",
        "version": "sequence_number"
    }'::jsonb,
    '{
        "subscribed": "subscribe",
        "unsubscribed": "revoke",
        "excluded": "exclude"
    }'::jsonb,
    ARRAY['revoke']
)
ON CONFLICT (source_id) DO NOTHING;

SELECT *
FROM replaylab_v2.source_contracts
ORDER BY source_id;

CREATE OR REPLACE FUNCTION replaylab_v2.normalize_event(
    p_source_id TEXT,
    p_payload JSONB
)
RETURNS TABLE (
    operation TEXT,
    source_version INTEGER,
    authorized BOOLEAN,
    new_allowed BOOLEAN
)
LANGUAGE plpgsql
STABLE
AS $$
DECLARE
    v_contract replaylab_v2.source_contracts%ROWTYPE;
    v_raw_operation TEXT;
    v_operation TEXT;
    v_version_text TEXT;

BEGIN

    -- 1. Retrieve the registered source contract.
    SELECT *
    INTO v_contract
    FROM replaylab_v2.source_contracts sc
    WHERE sc.source_id = p_source_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Unknown source: %', p_source_id;
    END IF;

    -- 2. Validate payload structure.
    IF jsonb_typeof(p_payload)
        IS DISTINCT FROM 'object' THEN
        RAISE EXCEPTION 'Expected a JSON object';
    END IF;

    -- 3. Extract fields using configured mappings.
    v_raw_operation :=
        p_payload ->>
        (v_contract.field_mapping ->> 'operation');

    v_version_text :=
        p_payload ->>
        (v_contract.field_mapping ->> 'version');

    -- 4. Translate vendor-specific operations.
    v_operation :=
        v_contract.operation_mapping ->> v_raw_operation;

    IF v_operation IS NULL
       OR v_operation NOT IN (
           'subscribe', 'revoke', 'exclude'
       ) THEN
        RAISE EXCEPTION
            'Missing or unsupported operation for source %',
            p_source_id;
    END IF;

    -- 5. Validate source version.
    IF v_version_text IS NULL
       OR v_version_text !~ '^[1-9][0-9]{0,9}$' THEN
        RAISE EXCEPTION 'Invalid source version';
    END IF;

    IF v_version_text::BIGINT > 2147483647 THEN
        RAISE EXCEPTION 'Source version exceeds range';
    END IF;

    -- 6. Determine authority and return canonical event.
    RETURN QUERY
    SELECT
        v_operation,
        v_version_text::INTEGER,

        COALESCE(
            v_operation = ANY(
                v_contract.authorized_operations
            ),
            FALSE
        ),

        CASE v_operation
            WHEN 'subscribe' THEN TRUE
            WHEN 'revoke' THEN FALSE
            ELSE NULL::BOOLEAN
        END;

END;
$$;

CREATE TABLE IF NOT EXISTS replaylab_v2.ingestion_state (
    run_id UUID NOT NULL,
    history_id TEXT NOT NULL,
    executor TEXT NOT NULL
        CHECK (executor IN ('naive', 'safe')),

    allowed BOOLEAN NOT NULL DEFAULT TRUE,
    consent_version INTEGER NOT NULL DEFAULT 1,
    excluded BOOLEAN NOT NULL DEFAULT FALSE,

    created_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),

    PRIMARY KEY (run_id, history_id, executor)
);

CREATE OR REPLACE FUNCTION replaylab_v2.ingest_event(
    p_run_id UUID,
    p_history_id TEXT,
    p_executor TEXT,
    p_source_id TEXT,
    p_payload JSONB
)
RETURNS replaylab_v2.ingestion_state
LANGUAGE plpgsql
VOLATILE
SECURITY INVOKER
AS $$
DECLARE
    v_event RECORD;
    v_next RECORD;
    v_state replaylab_v2.ingestion_state%ROWTYPE;

BEGIN

    -- 1. Validate executor selection.
    IF p_executor IS NULL
       OR p_executor NOT IN ('naive', 'safe') THEN
        RAISE EXCEPTION 'Unsupported executor';
    END IF;

    -- 2. Normalize the raw vendor payload.
    SELECT *
    INTO STRICT v_event
    FROM replaylab_v2.normalize_event(
        p_source_id,
        p_payload
    );

    -- 3. Initialize isolated state if needed.
    INSERT INTO replaylab_v2.ingestion_state (
        run_id,
        history_id,
        executor
    )
    VALUES (
        p_run_id,
        p_history_id,
        p_executor
    )
    ON CONFLICT DO NOTHING;

    -- 4. Lock the current state.
    SELECT *
    INTO STRICT v_state
    FROM replaylab_v2.ingestion_state
    WHERE run_id = p_run_id
      AND history_id = p_history_id
      AND executor = p_executor
    FOR UPDATE;

    -- 5. Evaluate the incoming event.
    SELECT *
    INTO STRICT v_next
    FROM replaylab_v2.apply_event(
        p_executor,
        v_state.allowed,
        v_state.consent_version,
        v_state.excluded,
        v_event.operation,
        v_event.source_version,
        v_event.authorized,
        v_event.new_allowed
    );

    -- 6. Persist only if the state changes.
    IF (
        v_state.allowed,
        v_state.consent_version,
        v_state.excluded
    ) IS DISTINCT FROM (
        v_next.allowed,
        v_next.consent_version,
        v_next.excluded
    ) THEN

        UPDATE replaylab_v2.ingestion_state
        SET
            allowed = v_next.allowed,
            consent_version = v_next.consent_version,
            excluded = v_next.excluded
        WHERE run_id = p_run_id
          AND history_id = p_history_id
          AND executor = p_executor
        RETURNING * INTO v_state;

    END IF;

    -- 7. Return persisted state.
    RETURN v_state;

END;
$$;

REVOKE EXECUTE ON FUNCTION replaylab_v2.ingest_event(
    UUID, TEXT, TEXT, TEXT, JSONB
) FROM PUBLIC;

CREATE TABLE IF NOT EXISTS replaylab_v2.raw_event_fixtures (
    event_id TEXT PRIMARY KEY
        REFERENCES replaylab_v2.event_catalog(event_id),

    source_id TEXT NOT NULL
        REFERENCES replaylab_v2.source_contracts(source_id),

    payload JSONB NOT NULL
);

INSERT INTO replaylab_v2.raw_event_fixtures
VALUES
(
    'E01',
    'vendor_a',
    '{"action":"OPT_IN","revision":1}'::jsonb
),
(
    'E02',
    'vendor_a',
    '{"action":"OPT_OUT","revision":2}'::jsonb
),
(
    'E03',
    'vendor_a',
    '{"action":"OPT_IN","revision":3}'::jsonb
),
(
    'E04',
    'vendor_b',
    '{"status":"subscribed","sequence_number":4}'::jsonb
),
(
    'E05',
    'vendor_a',
    '{"action":"SUPPRESS","revision":2}'::jsonb
),
(
    'E06',
    'vendor_b',
    '{"status":"unsubscribed","sequence_number":4}'::jsonb
)
ON CONFLICT (event_id) DO NOTHING;

SELECT *
FROM replaylab_v2.raw_event_fixtures
ORDER BY event_id;

CREATE TABLE IF NOT EXISTS replaylab_v2.ingestion_runs (
    run_id UUID PRIMARY KEY,
    started_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),
    completed_at TIMESTAMPTZ,
    histories_tested INTEGER,
    deliveries_processed INTEGER
);
