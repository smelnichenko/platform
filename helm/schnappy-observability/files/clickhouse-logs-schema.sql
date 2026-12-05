-- Log storage schema. Runs idempotently via the clickhouse-init Job, a
-- post-install/post-upgrade hook: Argo runs it at every sync.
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
-- directory fsynced before the answer (on ext4, ten's, a directory's fsync also
-- commits the journal that holds the part's rename). Without it a hard reset of
-- ten lost lines fluent-bit had already been told were stored, and left their
-- parts broken (2026-12-03: 184 of them, 0 B, over the limit of 100; the table did
-- not load).
-- Here, not in the CREATE, so a new table and the one already on ten take it
-- from one statement; a table setting, metadata only, no restart. A merge's files
-- stay unsynced (fsync_part_directory syncs its directory): its source parts are
-- kept 480 s after it (old_parts_lifetime), and a broken merged part is replaced by
-- them at the next start. That relies on the kernel's writeback, about 35 s here
-- (2026-12-03: the last line kept was written 35 s before the reset), which nothing
-- bounds; min_compressed_bytes_to_fsync_after_merge would.
-- Cost: every file of an insert's part and its directories synced, on the data
-- volume ten's other stateful pods share (CI prints the counts per insert).
-- Undo through git: this ALTER replaced by
-- ALTER TABLE logs.podlogs RESET SETTING fsync_after_insert, fsync_part_directory
-- (a no-op once reset), which the init Job applies at the next sync.
ALTER TABLE logs.podlogs
    MODIFY SETTING fsync_after_insert = 1, fsync_part_directory = 1;
