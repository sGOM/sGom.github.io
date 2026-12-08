-- 자동 분석 조건 미달과 누적을 확인한다. 실행: psql -U postgres -X -f threshold.sql
\set ON_ERROR_STOP on
DROP DATABASE IF EXISTS "slow-query-after-restart-threshold";
CREATE DATABASE "slow-query-after-restart-threshold";
\c "slow-query-after-restart-threshold"

CREATE TABLE va (ws_id uuid NOT NULL, item int NOT NULL, PRIMARY KEY (ws_id, item));

-- 이전 인스턴스 10개 × 1,000행. 변경량을 먼저 반영시킨 뒤 ANALYZE 해야 누적이 0에서 시작한다
INSERT INTO va
SELECT ('00000000-0000-0000-0000-' || lpad(w::text, 12, '0'))::uuid, i
FROM generate_series(1, 10) w, generate_series(1, 1000) i;
SELECT pg_stat_force_next_flush();
ANALYZE va;
SELECT pg_stat_force_next_flush();
SELECT n_mod_since_analyze AS start_mod FROM pg_stat_user_tables WHERE relname = 'va';

\echo [1] 첫 번째 기동: 새 ID로 939행
INSERT INTO va SELECT '11111111-1111-1111-1111-111111111111', i FROM generate_series(1, 939) i;
SELECT pg_stat_force_next_flush();
SELECT n_mod_since_analyze FROM pg_stat_user_tables WHERE relname = 'va';
SELECT pg_sleep(180);
SELECT n_mod_since_analyze, last_autoanalyze IS NOT NULL AS autoanalyzed
FROM pg_stat_user_tables WHERE relname = 'va';
EXPLAIN (ANALYZE, TIMING OFF, SUMMARY OFF)
SELECT * FROM va WHERE ws_id = '11111111-1111-1111-1111-111111111111';

\echo [2] 두 번째 기동: 다른 새 ID로 939행
INSERT INTO va SELECT '22222222-2222-2222-2222-222222222222', i FROM generate_series(1, 939) i;
SELECT pg_stat_force_next_flush();
SELECT n_mod_since_analyze FROM pg_stat_user_tables WHERE relname = 'va';
EXPLAIN (ANALYZE, TIMING OFF, SUMMARY OFF)
SELECT * FROM va WHERE ws_id = '22222222-2222-2222-2222-222222222222';
SELECT pg_sleep(180);
SELECT n_mod_since_analyze, last_autoanalyze IS NOT NULL AS autoanalyzed
FROM pg_stat_user_tables WHERE relname = 'va';
EXPLAIN (ANALYZE, TIMING OFF, SUMMARY OFF)
SELECT * FROM va WHERE ws_id = '22222222-2222-2222-2222-222222222222';
