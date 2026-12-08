---
title: 서버를 기동한 뒤 목록 조회가 120초 걸렸다
description: 기동할 때 적재한 행이 auto-analyze 조건에 못 미쳐, 새 식별자의 행 수를 1행으로 잘못 추정했다
pubDate: 2026-08-09
updatedDate: 2026-12-07
category: "데이터베이스"
tags: ["오답노트", "Database", "PostgreSQL", "성능"]
---

## 상황

이벤트 목록 조회를 동료가 개선했다. 개선된 조회를 여러 조건으로 직접 돌려 보다, 서버를 기동한 뒤 특정 조건에서 120초까지 걸리는 것을 찾았다. 같은 조회가 정상 조건에서는 4.8초였다.

이 조회는 이벤트 테이블과 관심 항목 매핑 테이블을 조인한다. 서버는 기동할 때 새 인스턴스 식별자로 매핑 테이블에 약 900행을 넣고, 테이블에는 약 1만 행이 있었다. 조회는 현재 인스턴스 식별자의 행만 조인한다.

## 환경

- autovacuum은 PostgreSQL 기본값이다. `autovacuum_analyze_threshold = 50`, `autovacuum_analyze_scale_factor = 0.1`
- 재현 실험은 PostgreSQL 16.15에서 했다.

## 증상

- 정상 조건에서 4.8초(`EXPLAIN ANALYZE`)인 조회가 120초까지 걸렸다.
- 매핑 테이블 노드의 추정은 1행, 실제는 939행이었다.
- 이벤트 테이블 스캔이 939번 반복됐다.

## 가설과 검증

> 가설 1: 옵티마이저가 조인 방식을 잘못 골랐을 것이다

쿼리를 개선한 뒤에도 남은 문제라, 인덱스를 더하기 전에 실행계획을 먼저 봤다. 다음은 구조만 남긴 축약이다.

```text
Nested Loop
  ->  매핑 테이블 스캔                (rows=1)  (actual rows=939 loops=1)
  ->  Bitmap Heap Scan on 이벤트 테이블          (actual loops=939)
```

옵티마이저는 바깥쪽을 1행으로 보고, 안쪽을 한 번만 돌면 된다고 계산해 Nested Loop을 골랐다. 실제 바깥쪽은 939행이라 이벤트 스캔이 939번 돌았다. **맞았다.**

> 가설 2: 1행이라는 추정은 통계에 새 식별자가 없어서일 것이다

새 인스턴스 식별자가 통계의 MCV(most common values) 목록에 없었다. **맞았다.**

## 원인

적재한 약 900행이 auto-analyze 조건에 못 미쳤다. 조건은 다음과 같다([PostgreSQL 16 문서](https://www.postgresql.org/docs/16/routine-vacuuming.html#AUTOVACUUM)).

```text
n_mod_since_analyze > autovacuum_analyze_threshold
                      + autovacuum_analyze_scale_factor × reltuples
```

기본값에서 `reltuples`가 1만이면 기준은 50 + 0.1 × 10,000 = 1,050이다. 939행만으로는 넘지 못하므로, 직전 분석 이후 다른 변경이 없었다면 통계가 그대로 남는다.

다만 조건은 마지막 분석 이후의 누적 변경량으로 판정한다. 이 테이블에 다른 갱신·삭제가 쌓이면 나중에 자동 분석이 돌 수 있다. 따라서 기동할 때마다 반드시 느려진다거나 저절로 회복되지 않는다고 말할 수는 없다.

통계에 없는 값은 다음 식으로 선택도를 추정한다([Row Estimation Examples](https://www.postgresql.org/docs/16/row-estimation-examples.html)).

```text
선택도 = (1 - sum(mcv_freqs)) / (num_distinct - num_mcv)
```

식별자 종류가 적은 테이블이라 기존 식별자가 모두 MCV에 들어 있었고, 빈도의 합이 거의 1이었다. 분자가 0에 가까우므로 추정 행 수도 0에 가깝다. 옵티마이저는 추정치를 최소 1행으로 올린다([`clamp_row_est`](https://github.com/postgres/postgres/blob/REL_16_STABLE/src/backend/optimizer/path/costsize.c)). 실제 939행이 1행이 된 자리다.

## 재현 절차

조건 미달과 누적을 빈 데이터베이스에서 확인했다. autovacuum은 끄지 않았다. 식별자 10개 × 1,000행을 넣고 `ANALYZE`한 뒤, 새 식별자 A로 939행을 넣고 180초를 기다렸다. 이어서 다른 새 식별자 B로 939행을 더 넣고 180초를 기다렸다. 스크립트는 `experiments/slow-query-after-restart/threshold.sql`이다.

| 시점 | `n_mod_since_analyze` | 자동 분석 | 방금 넣은 식별자의 추정/실제 |
|---|---|---|---|
| 첫 번째 적재, 180초 뒤 | 939 | 안 돌았다 | 1 / 939 |
| 두 번째 적재 직후 | 1,878 | 아직 | 1 / 939 |
| 두 번째 적재, 180초 뒤 | 0 | 돌았다 | 939 / 939 |

첫 적재는 1,050을 넘지 못해 3분이 지나도 추정이 1행이었다. 두 번째 적재로 누적이 1,878이 되자 자동 분석이 돌았고 추정이 맞아졌다. 첫 적재 뒤의 계획은 다음과 같다.

```text
 Index Only Scan using va_pkey on va  (cost=0.29..4.30 rows=1 width=20) (actual rows=939 loops=1)
   Index Cond: (ws_id = '11111111-1111-1111-1111-111111111111'::uuid)
   Heap Fetches: 0
```

## 해결

적재 직후 명시적으로 `ANALYZE`를 실행해 새 식별자를 통계에 넣었다. 조회는 평소 수준인 4\~5초로 돌아왔다.

`ANALYZE`는 적재한 트랜잭션 안에서 하거나, 적재를 커밋한 뒤에 한다. 커밋하기 전에 다른 연결에서 분석하면 새 행이 통계에 들어가지 않는다.

조치 전후의 실행계획은 별도 실험으로 비교했다. 이벤트 30만 행, 식별자당 매핑 1,000행이고, 통계가 낡은 상태를 고정하려고 `autovacuum_enabled = off`로 껐다. 기존 1,000행에 1,000행을 더해 조건을 넘기는 구성이므로, 이 실험이 재현하는 것은 조건 미달이 아니라 **낡은 통계가 만드는 결과**다. 병렬 워커 0, `default_statistics_target` 100, `shared_buffers` 128MB로 워밍업 없이 2026-11-05에 전후 각 3회 실행한 중앙값이다.

| | 옵티마이저가 고른 조인 | 매핑 추정/실제 | 이벤트 스캔 반복 | 버퍼(shared) | 실행 시간 |
|---|---|---|---|---|---|
| ANALYZE 전 | Nested Loop | 1 / 1,000 | 1,000회 | 1,727,016 | 1,832.696 ms |
| ANALYZE 후 | Hash Join | 1,000 / 1,000 | 1회 | 1,742 | 2.809 ms |

데이터와 쿼리, 인덱스는 그대로 두고 `ANALYZE`만 했다. 조인 방식은 강제하지 않았다. 재현 구조는 [db-test-lab](https://github.com/sGOM/db-test-lab)의 `tests/test_planner_stats.py`에 있다. 표의 수치는 그 구조를 조인 강제 없이 따로 실행한 결과다.

## 남은 문제

정상 조건의 4\~5초는 이 조치로 줄지 않는다. 조치는 잘못된 추정이 만든 120초를 없앤 것이다.

테이블별로 `autovacuum_analyze_scale_factor`를 낮춰도 적재 직후의 분석은 보장되지 않는다. autovacuum은 주기적으로 깨어나 조건을 검사하므로, 그 사이에 들어온 조회는 낡은 통계를 쓴다.

이 조치는 해당 적재 경로에만 적용된다. 같은 모양의 적재가 다른 경로에도 있으면 막지 못한다.

## 배운 것

실행계획에서 추정 rows와 actual rows의 차이를 먼저 본다.
통계가 낡은 것을 의심하면 이번 적재량만 보지 않고 누적 변경량(`n_mod_since_analyze`)을 발동 조건과 비교한다.

## 참고

- [PostgreSQL 16 — Row Estimation Examples](https://www.postgresql.org/docs/16/row-estimation-examples.html)
- [PostgreSQL 16 — The Autovacuum Daemon](https://www.postgresql.org/docs/16/routine-vacuuming.html#AUTOVACUUM)
