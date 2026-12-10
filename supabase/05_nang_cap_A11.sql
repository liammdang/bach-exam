-- =====================================================================
-- BACH INSTITUT · Bài thi online · Nâng cấp 10/12/2026
-- Viết dựa trên database đang chạy (export ngày 10/12). Chạy 1 lần trong SQL Editor.
--   + Thêm đề A1.1 (chọn đề khi tạo buổi thi), phần mới "grammatik"
--   + Giữ nguyên cách thi hiện tại: cô bấm bắt đầu, học viên tự sang phần,
--     hết giờ tự chuyển phần, hết giờ phần cuối tự nộp
--   + Chống mất bài viết: lưu bản cũ của bài Schreiben, cô khôi phục được
-- Không xoá hay sửa dữ liệu A1.2 (đề, ảnh, buổi thi, bài làm đều giữ nguyên).
-- Chạy lại nhiều lần cũng không sao.
-- =====================================================================
begin;

-- 1. Bảng và cột mới ---------------------------------------------------
create table if not exists public.exam_exams (
  id text primary key,
  title text not null,
  sections text[] not null,
  durations jsonb not null default '{}'::jsonb
);
insert into public.exam_exams (id, title, sections, durations) values
  ('a12', 'A1.2 Abschlussprüfung', array['hoeren','lesen','schreiben'], '{"hoeren":1200,"lesen":1500,"schreiben":900}'),
  ('a11', 'A1.1 Abschlussprüfung', array['grammatik','lesen','schreiben'], '{"grammatik":1200,"lesen":1200,"schreiben":1200}')
on conflict (id) do update set title = excluded.title, sections = excluded.sections, durations = excluded.durations;

alter table public.exam_blocks add column if not exists exam_id text not null default 'a12' references public.exam_exams(id);
alter table public.exam_blocks drop constraint if exists exam_blocks_section_check;
alter table public.exam_blocks add constraint exam_blocks_section_check check (section in ('hoeren','grammatik','lesen','schreiben'));

alter table public.exam_assets add column if not exists exam_id text not null default 'a12' references public.exam_exams(id);
alter table public.exam_assets add column if not exists section text;
update public.exam_assets set section = split_part(path, '/', 1) where section is null;

alter table public.exam_sessions add column if not exists exam_id text not null default 'a12' references public.exam_exams(id);
alter table public.exam_sessions add column if not exists dur_grammatik int not null default 1200;
alter table public.exam_sessions drop constraint if exists exam_sessions_dur_grammatik_check;
alter table public.exam_sessions add constraint exam_sessions_dur_grammatik_check check (dur_grammatik between 60 and 7200);
alter table public.exam_sessions drop constraint if exists exam_sessions_phase_check;
alter table public.exam_sessions add constraint exam_sessions_phase_check check (phase in ('lobby','hoeren','grammatik','lesen','schreiben','finished'));

alter table public.exam_attempts drop constraint if exists exam_attempts_phase_ck;
alter table public.exam_attempts add constraint exam_attempts_phase_ck check (phase in ('lobby','hoeren','grammatik','lesen','schreiben'));

create table if not exists public.exam_response_history (
  id bigserial primary key,
  attempt_id uuid not null references public.exam_attempts(id) on delete cascade,
  block_id text not null,
  value text not null,
  saved_at timestamptz not null default now()
);
create index if not exists exam_response_history_idx on public.exam_response_history (attempt_id, block_id, saved_at desc);

-- chỉ giáo viên đọc được, không ai ghi trực tiếp (giống các bảng exam_ khác)
do $$ declare t text; begin
  foreach t in array array['exam_exams','exam_response_history'] loop
    execute format('alter table public.%I enable row level security', t);
    execute format('drop policy if exists exam_admin_read on public.%I', t);
    execute format('create policy exam_admin_read on public.%I for select to authenticated using (public.exam_is_admin())', t);
    execute format('revoke all on public.%I from anon, authenticated', t);
    execute format('grant select on public.%I to authenticated', t);
  end loop;
end $$;

-- 2. Hàm phụ ---------------------------------------------------------
create or replace function public.exam__dur(s public.exam_sessions, sec text) returns int
language sql immutable as $$
  select case sec when 'hoeren' then s.dur_hoeren when 'grammatik' then s.dur_grammatik
                  when 'lesen' then s.dur_lesen else s.dur_schreiben end;
$$;

create or replace function public.exam__sections(p_exam_id text) returns text[]
language sql stable security definer set search_path = public as $$
  select coalesce((select sections from exam_exams where id = p_exam_id), array['hoeren','lesen','schreiben']);
$$;

-- phần sau phần p_sec (null nếu là phần cuối)
create or replace function public.exam__next_sec(p_exam_id text, p_sec text) returns text
language sql stable security definer set search_path = public as $$
  select (exam__sections(p_exam_id))[array_position(exam__sections(p_exam_id), p_sec) + 1];
$$;

create or replace function public.exam__scores(p_attempt_id uuid) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare a exam_attempts; s exam_sessions; sec text; n int; raw int; pts numeric;
        arr jsonb := '[]'::jsonb; sum_mc numeric := 0; nfields int; schreiben numeric; total numeric;
begin
  select * into a from exam_attempts where id = p_attempt_id;
  select * into s from exam_sessions where id = a.session_id;
  foreach sec in array exam__sections(s.exam_id) loop
    if sec = 'schreiben' then continue; end if;
    select count(*) into n from exam_blocks where exam_id = s.exam_id and section = sec and kind in ('mc','rf');
    raw := exam__raw(a.id, sec);
    pts := case when n > 0 then round(raw * 25.0 / n, 1) else 0 end;
    sum_mc := sum_mc + pts;
    arr := arr || jsonb_build_object('section', sec, 'raw', raw, 'total', n, 'points', pts);
  end loop;
  select count(*) into nfields from exam_blocks where exam_id = s.exam_id and kind in ('field','choice');
  schreiben := case when a.schreiben_t1 is not null and a.schreiben_t2 is not null
                    then round((a.schreiben_t1 + a.schreiben_t2) * 25.0 / (nfields + 10), 1) end;
  total := case when schreiben is not null and a.sprechen is not null then sum_mc + schreiben + a.sprechen end;
  return jsonb_build_object('sections', arr, 't1_max', nfields, 'schreiben', schreiben, 'sprechen', a.sprechen, 'total', total);
end $$;

create or replace function public.exam__t1_suggest(p_block_id text, p_value text) returns jsonb
language plpgsql immutable as $$
declare v text := lower(regexp_replace(trim(coalesce(p_value,'')), '[.\s]+$', ''));
        ok boolean := false; note text := '';
begin
  if v = '' then return jsonb_build_object('ok', false, 'note', 'Bỏ trống'); end if;
  case p_block_id
    when 'S01' then ok := v in ('4','vier','4 personen','vier personen');
    when 'S02' then ok := v in ('2','zwei','2 kinder','zwei kinder');
    when 'S03' then ok := v like '%seeheim%'; if ok and v <> 'seeheim' then note := 'Có thêm chữ, kiểm tra lại'; end if;
    when 'S04' then ok := v = 'bar';
    when 'S05' then ok := v ~ 'sonntag' or v ~ '\d{1,2}\s*\.\s*\d{1,2}'; if ok then note := 'Kiểm tra ngày có đúng Chủ nhật tới không'; end if;
    when 'A11_S01' then ok := v like '%lyon%'; if ok and v !~ '^lyon(,? *frankreich)?$' then note := 'Có thêm chữ, kiểm tra lại'; end if;
    when 'A11_S02' then ok := v like '%englisch%'; if ok and v <> 'englisch' then note := 'Có thêm chữ, kiểm tra lại'; end if;
    when 'A11_S03' then ok := v ~ '(6|sechs)' and v ~ 'monat'; if not ok and v ~ '(6|sechs)' then note := 'Thiếu chữ "Monate"?'; end if;
    when 'A11_S04' then ok := v = '9-12';
    else ok := false;
  end case;
  return jsonb_build_object('ok', ok, 'note', note);
end $$;

-- 3. Luồng thi của học viên (giữ nguyên logic cũ, chỉ đổi danh sách phần theo đề) --
create or replace function public.exam__advance(p_attempt_id uuid) returns public.exam_attempts
language plpgsql security definer set search_path = public as $$
declare a exam_attempts; s exam_sessions; i int := 0; secs text[]; nx text;
begin
  select * into a from exam_attempts where id = p_attempt_id for update;
  select * into s from exam_sessions where id = a.session_id;
  if a.status <> 'active' then return a; end if;
  secs := exam__sections(s.exam_id);
  if a.phase = 'lobby' and s.phase not in ('lobby','finished') then
    update exam_attempts set phase = secs[1], phase_started_at = s.phase_started_at,
      phase_ends_at = coalesce(s.phase_ends_at, now() + make_interval(secs => exam__dur(s, secs[1])))
    where id = a.id returning * into a;
  end if;
  while i < 5 and a.status = 'active' and a.phase <> 'lobby'
        and a.phase_ends_at is not null and now() > a.phase_ends_at + interval '20 seconds' loop
    i := i + 1;
    nx := exam__next_sec(s.exam_id, a.phase);
    if nx is not null then
      update exam_attempts set phase = nx, phase_started_at = now(), phase_ends_at = now() + make_interval(secs => exam__dur(s, nx))
      where id = a.id returning * into a;
    else
      update exam_attempts set status = 'submitted', submitted_at = now(), submit_reason = 'time_up'
      where id = a.id returning * into a;
    end if;
  end loop;
  return a;
end $$;

create or replace function public.exam_next(p_token text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare a exam_attempts; s exam_sessions; nx text;
begin
  a := exam__attempt(p_token);
  a := exam__advance(a.id);
  if a.status <> 'active' then perform exam__err('ALREADY_SUBMITTED'); end if;
  select * into s from exam_sessions where id = a.session_id;
  if s.phase = 'finished' then perform exam__err('SESSION_FINISHED'); end if;
  if a.phase = 'lobby' then perform exam__err('NO_NEXT'); end if;
  nx := exam__next_sec(s.exam_id, a.phase);
  if nx is null then perform exam__err('NO_NEXT'); end if;
  update exam_attempts set phase = nx, phase_started_at = now(), phase_ends_at = now() + make_interval(secs => exam__dur(s, nx)) where id = a.id;
  return jsonb_build_object('ok', true);
end $$;

create or replace function public.exam_state(p_token text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare a exam_attempts; s exam_sessions; secs text[];
begin
  a := exam__attempt(p_token);
  a := exam__advance(a.id);
  update exam_attempts set last_seen_at = now() where id = a.id;
  select * into s from exam_sessions where id = a.session_id;
  secs := exam__sections(s.exam_id);
  return jsonb_build_object(
    'now', now(), 'title', s.title, 'code', s.code,
    'exam_id', s.exam_id, 'sections', to_jsonb(secs),
    'durations', (select jsonb_object_agg(x, exam__dur(s, x)) from unnest(secs) x),
    'phase', case when s.phase = 'finished' then 'finished' else a.phase end,
    'phase_started_at', a.phase_started_at, 'phase_ends_at', a.phase_ends_at,
    'phase_open', a.phase <> 'lobby' and now() < a.phase_ends_at,
    'name', a.full_name, 'status', a.status, 'submitted_at', a.submitted_at);
end $$;

create or replace function public.exam_section(p_token text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare a exam_attempts; s exam_sessions;
begin
  a := exam__attempt(p_token);
  select * into s from exam_sessions where id = a.session_id;
  if a.status <> 'active' or s.phase = 'finished' or a.phase = 'lobby' then
    return jsonb_build_object('section', null, 'blocks', '[]'::jsonb, 'responses', '{}'::jsonb, 'images', '{}'::jsonb);
  end if;
  return jsonb_build_object(
    'section', a.phase,
    'blocks', coalesce((select jsonb_agg(jsonb_build_object('id', b.id, 'kind', b.kind, 'scored', b.scored, 'data', b.data) order by b.position)
      from exam_blocks b where b.exam_id = s.exam_id and b.section = a.phase), '[]'::jsonb),
    'responses', coalesce((select jsonb_object_agg(r.block_id, r.value)
      from exam_responses r join exam_blocks b on b.id = r.block_id
      where r.attempt_id = a.id and b.section = a.phase), '{}'::jsonb),
    'images', coalesce((select jsonb_object_agg(x.path, 'data:' || x.mime || ';base64,' || translate(encode(x.data, 'base64'), E'\n', ''))
      from exam_assets x where x.exam_id = s.exam_id and x.section = a.phase), '{}'::jsonb));
end $$;

create or replace function public.exam_save(p_token text, p_values jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare a exam_attempts; s exam_sessions; k text; v text; b exam_blocks; n int := 0;
        old text; last_hist timestamptz;
begin
  a := exam__attempt(p_token);
  if a.status <> 'active' then perform exam__err('ALREADY_SUBMITTED'); end if;
  select * into s from exam_sessions where id = a.session_id;
  if s.phase = 'finished' or a.phase = 'lobby' then perform exam__err('PHASE_CLOSED'); end if;
  if now() > a.phase_ends_at + interval '20 seconds' then perform exam__err('PHASE_CLOSED'); end if;
  if jsonb_typeof(p_values) <> 'object' then perform exam__err('BAD_INPUT'); end if;
  for k, v in select key, value from jsonb_each_text(p_values) loop
    select * into b from exam_blocks where id = k;
    if not found or not b.scored or b.exam_id <> s.exam_id then perform exam__err('BAD_QUESTION'); end if;
    if b.section <> a.phase then perform exam__err('WRONG_SECTION'); end if;
    v := coalesce(v, '');
    if char_length(v) > 3000 then perform exam__err('TOO_LONG'); end if;
    if b.kind = 'essay' then
      -- giữ bản cũ: tối đa 1 bản/30 giây, và luôn giữ khi bài bị xoá mất nhiều
      select value into old from exam_responses where attempt_id = a.id and block_id = k;
      if old is not null and old <> v and char_length(trim(old)) >= 10 then
        select max(saved_at) into last_hist from exam_response_history where attempt_id = a.id and block_id = k;
        if last_hist is null or now() - last_hist > interval '30 seconds' or char_length(v) < char_length(old) * 0.6 then
          insert into exam_response_history (attempt_id, block_id, value) values (a.id, k, old);
        end if;
      end if;
    end if;
    if v <> '' then
      if b.kind = 'rf' and v not in ('R','F') then perform exam__err('BAD_VALUE'); end if;
      if b.kind in ('mc','choice') and not exists (select 1 from jsonb_array_elements(b.data->'options') o where o->>'key' = v) then
        perform exam__err('BAD_VALUE');
      end if;
      insert into exam_responses (attempt_id, block_id, value, updated_at) values (a.id, k, v, now())
      on conflict (attempt_id, block_id) do update set value = excluded.value, updated_at = now();
    else
      delete from exam_responses where attempt_id = a.id and block_id = k;
    end if;
    n := n + 1;
  end loop;
  update exam_attempts set last_seen_at = now() where id = a.id;
  return jsonb_build_object('saved', n, 'at', now());
end $$;

create or replace function public.exam_submit(p_token text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare a exam_attempts; s exam_sessions; secs text[];
begin
  a := exam__attempt(p_token);
  if a.status = 'submitted' then return jsonb_build_object('status', 'submitted', 'submitted_at', a.submitted_at); end if;
  select * into s from exam_sessions where id = a.session_id;
  secs := exam__sections(s.exam_id);
  if a.phase <> secs[array_length(secs, 1)] and s.phase <> 'finished' then perform exam__err('SUBMIT_NOT_YET'); end if;
  update exam_attempts set status = 'submitted', submitted_at = now(), submit_reason = 'student' where id = a.id returning * into a;
  return jsonb_build_object('status', 'submitted', 'submitted_at', a.submitted_at);
end $$;

-- 4. Hàm cho giáo viên -------------------------------------------------
create or replace function public.exam_admin_list_exams() returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  perform exam__require_admin();
  return coalesce((select jsonb_agg(to_jsonb(e) order by e.id) from exam_exams e), '[]'::jsonb);
end $$;

-- Tạo buổi thi có chọn đề. (Hàm cũ với p_dur_hoeren... vẫn giữ, tạo buổi A1.2.)
create or replace function public.exam_admin_create_session(
  p_title text, p_code text, p_exam_id text, p_durations jsonb, p_max_students int default 6) returns jsonb
language plpgsql security definer set search_path = public as $$
declare s exam_sessions; e exam_exams; c text := upper(trim(coalesce(p_code,''))); sec text; d int;
begin
  perform exam__require_admin();
  select * into e from exam_exams where id = p_exam_id;
  if not found then perform exam__err('EXAM_NOT_FOUND'); end if;
  foreach sec in array e.sections loop
    d := coalesce((p_durations->>sec)::int, (e.durations->>sec)::int, 1200);
    if d < 60 or d > 7200 then perform exam__err('BAD_DURATION'); end if;
  end loop;
  if c = '' then
    select string_agg(substr('ABCDEFGHJKMNPQRSTUVWXYZ23456789', 1 + floor(random() * 31)::int, 1), '') into c from generate_series(1, 6);
  end if;
  if c !~ '^[A-Z0-9]{4,12}$' then perform exam__err('CODE_FORMAT'); end if;
  if exists (select 1 from exam_sessions where code = c) then perform exam__err('CODE_TAKEN'); end if;
  insert into exam_sessions (title, code, exam_id, dur_hoeren, dur_grammatik, dur_lesen, dur_schreiben, max_students, created_by)
  values (coalesce(nullif(trim(p_title),''), e.title), c, e.id,
    coalesce((p_durations->>'hoeren')::int, (e.durations->>'hoeren')::int, 1200),
    coalesce((p_durations->>'grammatik')::int, (e.durations->>'grammatik')::int, 1200),
    coalesce((p_durations->>'lesen')::int, (e.durations->>'lesen')::int, 1500),
    coalesce((p_durations->>'schreiben')::int, (e.durations->>'schreiben')::int, 900),
    coalesce(p_max_students, 6), auth.uid())
  returning * into s;
  return to_jsonb(s);
end $$;

create or replace function public.exam_admin_list_sessions() returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  perform exam__require_admin();
  return coalesce((select jsonb_agg(to_jsonb(s) || jsonb_build_object(
      'exam_title', (select e.title from exam_exams e where e.id = s.exam_id),
      'n_students', (select count(*) from exam_attempts a where a.session_id = s.id),
      'n_submitted', (select count(*) from exam_attempts a where a.session_id = s.id and a.status = 'submitted'))
    order by s.created_at desc) from exam_sessions s), '[]'::jsonb);
end $$;

-- Bắt đầu: p_phase = 'start' (hoặc tên phần đầu tiên của đề) · Kết thúc: 'finished'
create or replace function public.exam_admin_set_phase(p_session_id uuid, p_phase text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare s exam_sessions; first text;
begin
  perform exam__require_admin();
  select * into s from exam_sessions where id = p_session_id for update;
  if not found then perform exam__err('SESSION_NOT_FOUND'); end if;
  first := (exam__sections(s.exam_id))[1];
  if p_phase in ('start', first) then
    if s.phase <> 'lobby' then perform exam__err('BAD_PHASE'); end if;
    update exam_sessions set phase = first, phase_started_at = now(), phase_ends_at = now() + make_interval(secs => exam__dur(s, first))
    where id = s.id returning * into s;
    update exam_attempts set phase = first, phase_started_at = s.phase_started_at, phase_ends_at = s.phase_ends_at
    where session_id = s.id and status = 'active' and phase = 'lobby';
  elsif p_phase = 'finished' then
    update exam_sessions set phase = 'finished', phase_ends_at = null where id = s.id returning * into s;
    update exam_attempts set status = 'submitted', submitted_at = now(), submit_reason = 'session_finished'
    where session_id = s.id and status = 'active';
  else
    perform exam__err('BAD_PHASE');
  end if;
  return to_jsonb(s);
end $$;

-- Cộng/bớt giờ cho phần đầu tiên (phần cả lớp làm cùng lúc)
create or replace function public.exam_admin_adjust_time(p_session_id uuid, p_seconds integer) returns jsonb
language plpgsql security definer set search_path = public as $$
declare s exam_sessions;
begin
  perform exam__require_admin();
  select * into s from exam_sessions where id = p_session_id for update;
  if s.phase = 'lobby' or s.phase = 'finished' then perform exam__err('NO_RUNNING_PHASE'); end if;
  if p_seconds = 0 then
    update exam_sessions set phase_ends_at = now() where id = s.id returning * into s;
  else
    update exam_sessions set phase_ends_at = greatest(now(), phase_ends_at) + make_interval(secs => p_seconds) where id = s.id returning * into s;
  end if;
  update exam_attempts set phase_ends_at = s.phase_ends_at where session_id = s.id and status = 'active' and phase = s.phase;
  return to_jsonb(s);
end $$;

create or replace function public.exam_admin_overview(p_session_id uuid) returns jsonb
language plpgsql security definer set search_path = public as $$
declare s exam_sessions; x record; secs text[];
begin
  perform exam__require_admin();
  select * into s from exam_sessions where id = p_session_id;
  if not found then perform exam__err('SESSION_NOT_FOUND'); end if;
  for x in select id from exam_attempts where session_id = s.id and status = 'active' loop
    perform exam__advance(x.id);
  end loop;
  secs := exam__sections(s.exam_id);
  return jsonb_build_object(
    'now', now(), 'session', to_jsonb(s),
    'exam', (select to_jsonb(e) from exam_exams e where e.id = s.exam_id),
    'totals', (select jsonb_object_agg(section, n) from (select section, count(*) n from exam_blocks where exam_id = s.exam_id and scored group by section) t),
    'attempts', coalesce((select jsonb_agg(jsonb_build_object(
        'id', a.id, 'full_name', a.full_name, 'status', a.status, 'joined_at', a.joined_at,
        'phase', a.phase, 'phase_ends_at', a.phase_ends_at,
        'last_seen_at', a.last_seen_at, 'submitted_at', a.submitted_at, 'submit_reason', a.submit_reason,
        'rejoin_allowed', a.rejoin_allowed, 'graded', a.schreiben_t1 is not null and a.schreiben_t2 is not null,
        'answered', (select jsonb_object_agg(sec, n) from (
            select b.section sec, count(r.block_id) n from exam_blocks b
            left join exam_responses r on r.block_id = b.id and r.attempt_id = a.id
            where b.exam_id = s.exam_id and b.scored group by b.section) t),
        'missing', (select jsonb_object_agg(sec, nums) from (
            select b.section sec, jsonb_agg((b.data->>'num')::int order by b.position) nums from exam_blocks b
            where b.exam_id = s.exam_id and b.scored and not exists (select 1 from exam_responses r where r.block_id = b.id and r.attempt_id = a.id)
            group by b.section) t),
        'raw', (select jsonb_object_agg(sec, exam__raw(a.id, sec)) from unnest(secs) sec where sec <> 'schreiben'),
        'hoeren_raw', exam__raw(a.id, 'hoeren'), 'lesen_raw', exam__raw(a.id, 'lesen')
      ) order by a.joined_at) from exam_attempts a where a.session_id = s.id), '[]'::jsonb));
end $$;

create or replace function public.exam_admin_attempt(p_attempt_id uuid) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare a exam_attempts; s exam_sessions;
begin
  perform exam__require_admin();
  select * into a from exam_attempts where id = p_attempt_id;
  if not found then perform exam__err('ATTEMPT_NOT_FOUND'); end if;
  select * into s from exam_sessions where id = a.session_id;
  return jsonb_build_object(
    'attempt', to_jsonb(a) - 'token',
    'session', to_jsonb(s),
    'exam', (select to_jsonb(e) from exam_exams e where e.id = s.exam_id),
    'scores', exam__scores(a.id),
    'hoeren_raw', exam__raw(a.id, 'hoeren'), 'lesen_raw', exam__raw(a.id, 'lesen'),
    'essay_task', (select b.data->'lines' from exam_blocks b where b.exam_id = s.exam_id and b.section = 'schreiben'
                   and b.kind = 'teil' and b.data->>'title' = 'Teil 2' limit 1),
    'items', (select jsonb_agg(jsonb_build_object(
        'id', b.id, 'section', b.section, 'kind', b.kind, 'data', b.data,
        'correct', k.correct, 'value', r.value, 'updated_at', r.updated_at,
        'is_correct', case when b.kind in ('mc','rf') then r.value is not distinct from k.correct end,
        'suggest', case when b.kind in ('field','choice') then exam__t1_suggest(b.id, r.value) end,
        'history', case when b.kind = 'essay' then (select coalesce(jsonb_agg(jsonb_build_object('value', h.value, 'saved_at', h.saved_at) order by h.saved_at desc), '[]'::jsonb)
                                                     from exam_response_history h where h.attempt_id = a.id and h.block_id = b.id) end
      ) order by array_position(exam__sections(s.exam_id), b.section), b.position)
      from exam_blocks b
      left join exam_answer_keys k on k.block_id = b.id
      left join exam_responses r on r.block_id = b.id and r.attempt_id = a.id
      where b.exam_id = s.exam_id and b.scored));
end $$;

create or replace function public.exam_admin_restore_essay(p_attempt_id uuid, p_block_id text, p_value text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare old text;
begin
  perform exam__require_admin();
  select value into old from exam_responses where attempt_id = p_attempt_id and block_id = p_block_id;
  if old is not null then
    insert into exam_response_history (attempt_id, block_id, value) values (p_attempt_id, p_block_id, old);
  end if;
  insert into exam_responses (attempt_id, block_id, value, updated_at) values (p_attempt_id, p_block_id, p_value, now())
  on conflict (attempt_id, block_id) do update set value = excluded.value, updated_at = now();
  return jsonb_build_object('ok', true);
end $$;

create or replace function public.exam_admin_results(p_session_id uuid) returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  perform exam__require_admin();
  return coalesce((select jsonb_agg(jsonb_build_object(
      'id', a.id, 'full_name', a.full_name, 'status', a.status, 'joined_at', a.joined_at, 'submitted_at', a.submitted_at,
      'schreiben_t1', a.schreiben_t1, 'schreiben_t2', a.schreiben_t2, 'sprechen', a.sprechen, 'teacher_note', a.teacher_note,
      'scores', exam__scores(a.id),
      'answers', (select jsonb_object_agg(r.block_id, r.value) from exam_responses r where r.attempt_id = a.id)
    ) order by a.joined_at) from exam_attempts a where a.session_id = p_session_id), '[]'::jsonb);
end $$;

create or replace function public.exam_admin_attempt_action(p_attempt_id uuid, p_action text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare last text;
begin
  perform exam__require_admin();
  if p_action = 'allow_rejoin' then update exam_attempts set rejoin_allowed = true where id = p_attempt_id;
  elsif p_action = 'reopen' then
    select (exam__sections(s.exam_id))[array_length(exam__sections(s.exam_id), 1)] into last
    from exam_attempts a join exam_sessions s on s.id = a.session_id where a.id = p_attempt_id;
    update exam_attempts set status = 'active', submitted_at = null, submit_reason = null,
      phase = coalesce(last, 'schreiben'), phase_started_at = now(), phase_ends_at = now() + interval '10 minutes' where id = p_attempt_id;
  elsif p_action = 'force_submit' then update exam_attempts set status = 'submitted', submitted_at = now(), submit_reason = 'admin' where id = p_attempt_id and status = 'active';
  elsif p_action = 'delete' then delete from exam_attempts where id = p_attempt_id;
  else perform exam__err('BAD_ACTION');
  end if;
  return jsonb_build_object('ok', true);
end $$;

-- 5. Quyền gọi hàm -----------------------------------------------------
revoke execute on function public.exam__dur(public.exam_sessions, text), public.exam__sections(text),
  public.exam__next_sec(text, text), public.exam__scores(uuid) from public, anon, authenticated;

grant execute on function public.exam_join(text, text), public.exam_state(text), public.exam_section(text),
  public.exam_save(text, jsonb), public.exam_submit(text), public.exam_next(text) to anon, authenticated;

revoke execute on function public.exam_admin_list_exams(), public.exam_admin_create_session(text, text, text, jsonb, int),
  public.exam_admin_restore_essay(uuid, text, text) from public, anon;
grant execute on function public.exam_admin_list_exams(), public.exam_admin_create_session(text, text, text, jsonb, int),
  public.exam_admin_restore_essay(uuid, text, text) to authenticated;

commit;

select 'Nâng cấp xong: ' || (select count(*) from public.exam_exams) || ' đề, '
  || (select count(*) from public.exam_sessions) || ' buổi thi cũ giữ nguyên, '
  || (select count(*) from public.exam_attempts) || ' bài làm cũ giữ nguyên' as ket_qua;
