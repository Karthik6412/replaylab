# ReplayLab

ReplayLab tests whether an ingestion pipeline stores the right state when deliveries arrive late, out of order, or more than once. The [interactive demo](https://vercel-replaylab-release.vercel.app/) is a static snapshot of verified synthetic results from Databricks Lakebase.

This standalone release contains reconstructed PostgreSQL scripts, independently fabricated fixtures, and the public demo frontend. The reconstruction comes from the original post-hackathon SQL walkthrough and reproduces the recorded Lakebase counts in a fresh embedded PostgreSQL database. The repository excludes the original hackathon dataset and the private Databricks app and template.

The original agent-powered application was a team submission that placed third at the Databricks × Minerva NYC Hackathon. Karthik Subramanian extended the ingestion reliability work after the event into ReplayLab's bounded verification experiment and public demo. The experiment uses independently fabricated fixtures.

## Architecture

![ReplayLab verification architecture](architecture.svg)

Both verification paths use bounded delivery histories and independently derived reference states. The model-based path compares computed state against the reference and selects the shortest counterexamples within the explored event space. The end-to-end path runs raw vendor fixtures through ingestion and compares the persisted PostgreSQL state against the same reference. The private Databricks app reads verification results. The public Vercel snapshot serves static assets and has no live database connection.

The generator enumerates every nonempty history over six canonical event types through depth four, allowing repetition. Declarative contracts map vendor-specific operation and version fields and define which operations each vendor can authorize. Generic normalization feeds the naive and corrected executors, which persist state on Lakebase PostgreSQL. Verification compares consent, consent version, and exclusion. The reporting view separates incorrect eligibility from internal-state failures with matching eligibility.

| Fictional schema | Operation field | Version field |
| --- | --- | --- |
| Vendor A | `action` | `revision` |
| Vendor B | `status` | `sequence_number` |
| Vendor C | `preference_event` | `event_revision` |

## Verified results

| Measure | Result |
| --- | ---: |
| Unique logical histories | 1,554 |
| Raw deliveries across A+B and C+B, counted once per run | 23,640 |
| Persisted-state comparisons across two configurations and two executors | 6,216 |
| Naive-executor failures | 2,064 |
| Naive failures that output-only validation would miss | 830 (40.2%) |
| Corrected-executor failures within the tested bounds | 0 |

Each configuration used the same 1,554 logical histories. Each produced 11,820 delivered events and 3,108 persisted-state comparisons. The latter includes 1,554 checks per executor. The separate model verification produced 3,108 comparisons in total. Those comparisons are excluded from the persisted-state totals.

## Reproduce the synthetic experiment

Use a new PostgreSQL database dedicated to ReplayLab and run these commands from the repository root. The setup scripts build the synthetic model and ingestion paths, run both vendor configurations, and create the reporting view.

```sh
createdb replaylab_repro
psql -X -v ON_ERROR_STOP=1 --single-transaction -d replaylab_repro \
  -f sql/01-model.sql -f sql/02-ingestion.sql \
  -f sql/03-experiments.sql -f sql/04-reporting.sql
psql -X -v ON_ERROR_STOP=1 -d replaylab_repro -f VERIFY_COUNTS.sql
```

The recovered SQL reproduced the complete result grid in a fresh PGlite 0.6.3 instance (PostgreSQL 19.0). The scripts reconstruct the experiment from the original SQL walkthrough. They have yet to be compared byte for byte with the deployed workspace source or tested via the standalone `psql` commands above.

## Run the static frontend locally

Open `public/index.html` in a browser. The frontend uses plain HTML, CSS, and JavaScript and needs no database, credentials, or build step.

### Verify an existing Lakebase run

Open Lakebase Postgres → your project → SQL Editor and select the database with the synthetic `replaylab_v2` schema. Run [VERIFY_COUNTS.sql](VERIFY_COUNTS.sql). The first result shows one run per fixture set with two executor rows. The second shows the per-executor comparisons. The third returns the headline counts, and the fourth returns the reporting view definition.

## Limits

The results cover sequential, bounded, independently fabricated histories in a shared logical version domain. Arbitrary event histories, production workloads, concurrent delivery, recovery, exactly-once delivery, and regulatory compliance fall outside this experiment.

Diagram sources: [editable SVG](architecture.svg) · [Mermaid](architecture.mmd) · [LinkedIn overview](architecture-linkedin.png).
