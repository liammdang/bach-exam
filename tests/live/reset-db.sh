#!/bin/sh
# Dựng lại DB giống hệt bản đang chạy (SQL 17/11 + các hàm export 10/12), có dữ liệu cũ, rồi chạy file nâng cấp
set -e
cd "$(dirname "$0")/../.."
P="psql -h /tmp -p 54329 -U postgres"
$P -q -c "select pg_terminate_backend(pid) from pg_stat_activity where datname = 'bach' and pid <> pg_backend_pid()" >/dev/null
$P -q -c "drop database if exists bach" -c "create database bach"
$P -d bach -v ON_ERROR_STOP=1 -q -f tests/live/supabase_stub.sql
$P -d bach -q -c "insert into auth.users(email,password) values ('gv@bach.test','matkhau123');"
for f in tests/live/old_sql/0[123]*.sql; do $P -d bach -v ON_ERROR_STOP=1 -q -t -f $f | sed '/^$/d'; done
sed "s/DOI_EMAIL_O_DAY@gmail.com/gv@bach.test/" tests/live/old_sql/04_cap_quyen_giao_vien.sql | $P -d bach -v ON_ERROR_STOP=1 -q -t | sed '/^$/d'
$P -d bach -v ON_ERROR_STOP=1 -q -f tests/live/live_replica.sql
# dữ liệu cũ: 1 buổi A1.2 đã thi xong (có điểm), 1 buổi A1.2 đang thi dở
$P -d bach -v ON_ERROR_STOP=1 -q <<'SQL'
insert into exam_sessions (id, title, code, phase) values ('00000000-0000-0000-0000-000000000001','A1.2 lớp tháng 11','OLD111','finished');
insert into exam_attempts (id, session_id, token, full_name, status, phase, schreiben_t1, schreiben_t2, sprechen, submitted_at)
values ('00000000-0000-0000-0000-0000000000a1','00000000-0000-0000-0000-000000000001', repeat('a',64), 'Học viên cũ', 'submitted', 'schreiben', 4, 8, 20, now() - interval '20 days');
insert into exam_responses (attempt_id, block_id, value) select '00000000-0000-0000-0000-0000000000a1', block_id, correct from exam_answer_keys limit 20;
insert into exam_responses (attempt_id, block_id, value) values ('00000000-0000-0000-0000-0000000000a1','S06','Liebe Anna, ich habe am Samstag Geburtstag.');
insert into exam_sessions (id, title, code, phase, phase_started_at, phase_ends_at) values ('00000000-0000-0000-0000-000000000002','A1.2 đang thi','LIVE22','hoeren', now() - interval '5 min', now() + interval '15 min');
insert into exam_attempts (id, session_id, token, full_name, phase, phase_started_at, phase_ends_at)
values ('00000000-0000-0000-0000-0000000000b1','00000000-0000-0000-0000-000000000002', repeat('b',64), 'Đang thi dở', 'lesen', now() - interval '2 min', now() + interval '23 min');
insert into exam_responses (attempt_id, block_id, value) values ('00000000-0000-0000-0000-0000000000b1','H01','b');
SQL
$P -d bach -tAc "select 'TRƯỚC nâng cấp: ' || (select count(*) from exam_blocks) || ' khối, ' || (select count(*) from exam_assets) || ' ảnh, ' || (select count(*) from exam_responses) || ' câu trả lời'"
[ "$1" = "old" ] && exit 0
for f in supabase/05_nang_cap_A11.sql supabase/06_de_A11.sql supabase/07_anh_A11_*.sql; do
  $P -d bach -v ON_ERROR_STOP=1 -q -t -f $f 2>&1 | grep -v NOTICE | sed '/^$/d'
done
