-- Log storage schema. Runs idempotently via the post-install
-- Helm hook (clickhouse-init-job).
--
-- The TTL clause references __TTL_DAYS__ which the init Job substitutes
-- from .Values.clickhouse.retention.days at apply time (sed -i in the
-- container) so the SQL file stays portable.
--
-- TTL must be wrapped in toDateTime() because ClickHouse 24.x rejects
-- TTL on a DateTime64 column directly (BAD_TTL_EXPRESSION).

CREATE DATABASE IF NOT EXISTS logs;

CREATE TABLE IF NOT EXISTS logs.podlogs
(
    timestamp     DateTime64(3, 'UTC'),
    level         LowCardinality(String),
    namespace     LowCardinality(String),
    pod           String,
    container     LowCardinality(String),
    node          LowCardinality(String),
    app           LowCardinality(String),
    component     LowCardinality(String),
    stream        LowCardinality(String),
    message       String,
    -- traceId/spanId promoted out of `fields` map for indexed lookup;
    -- empty string when the log line wasn't structured.
    trace_id      LowCardinality(String) DEFAULT '',
    span_id       LowCardinality(String) DEFAULT '',
    labels        Map(LowCardinality(String), String),
    fields        Map(LowCardinality(String), String),
    INDEX idx_message_tokens tokens(message) TYPE bloom_filter GRANULARITY 4,
    INDEX idx_pod_bloom pod TYPE bloom_filter GRANULARITY 4,
    INDEX idx_trace_id trace_id TYPE bloom_filter GRANULARITY 4
)
ENGINE = MergeTree
PARTITION BY toYYYYMMDD(timestamp)
ORDER BY (namespace, app, timestamp)
TTL toDateTime(timestamp) + INTERVAL __TTL_DAYS__ DAY DELETE
SETTINGS index_granularity = 8192;

-- Online migration for clusters that pre-date the trace_id column.
-- Both ALTER and ADD INDEX are metadata-only on MergeTree.
ALTER TABLE logs.podlogs
    ADD COLUMN IF NOT EXISTS trace_id LowCardinality(String) DEFAULT '',
    ADD COLUMN IF NOT EXISTS span_id  LowCardinality(String) DEFAULT '';
ALTER TABLE logs.podlogs
    ADD INDEX IF NOT EXISTS idx_trace_id trace_id TYPE bloom_filter GRANULARITY 4;

-- An insert ClickHouse has answered is on the disk: each new part's files and its
-- directory fsynced before the answer. Without it a hard reset of ten lost lines
-- fluent-bit had already been told were stored, and left their parts broken
-- (2026-12-03: 184 of them, over the limit, and the table did not load).
-- Here, not in the CREATE, so a new table and the one already on ten take it
-- from one statement; a table setting, metadata only, no restart. Merges are left
-- unsynced: a merge's source parts are kept 8 minutes after it (old_parts_lifetime,
-- 480 s), longer than the kernel holds data unwritten, for exactly this.
-- Cost: an insert syncs 19 files and 3 directories (platform CI); on a
-- workstation's disk an insert went 1.7 -> 40 ms (2026-12-04); on ten, at 0.2
-- inserts/s, a few more drive flushes a second.
-- Undo: take this ALTER out (the init Job applies it at every sync), then
-- ALTER TABLE logs.podlogs RESET SETTING fsync_after_insert, fsync_part_directory
ALTER TABLE logs.podlogs
    MODIFY SETTING fsync_after_insert = 1, fsync_part_directory = 1;
