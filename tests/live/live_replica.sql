-- Bản sao DB đang chạy (lấy từ export 10/12): cột phase của attempts + toàn bộ hàm
alter table exam_attempts add column if not exists phase text default 'lobby', add column if not exists phase_started_at timestamptz, add column if not exists phase_ends_at timestamptz;
alter table exam_attempts drop constraint if exists exam_attempts_phase_ck;
alter table exam_attempts add constraint exam_attempts_phase_ck check (phase in ('lobby','hoeren','lesen','schreiben'));
CREATE OR REPLACE FUNCTION public.exam__advance(p_attempt_id uuid)
 RETURNS exam_attempts
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare a exam_attempts; s exam_sessions; i int := 0;
begin
  select * into a from exam_attempts where id = p_attempt_id for update;
  select * into s from exam_sessions where id = a.session_id;
  if a.status <> 'active' then return a; end if;
  if a.phase = 'lobby' and s.phase in ('hoeren','lesen','schreiben') then
    update exam_attempts set phase = 'hoeren', phase_started_at = s.phase_started_at,
      phase_ends_at = coalesce(s.phase_ends_at, now() + make_interval(secs => s.dur_hoeren))
    where id = a.id returning * into a;
  end if;
  while i < 3 and a.status = 'active' and a.phase in ('hoeren','lesen','schreiben')
        and a.phase_ends_at is not null and now() > a.phase_ends_at + interval '20 seconds' loop
    i := i + 1;
    if a.phase = 'hoeren' then
      update exam_attempts set phase = 'lesen', phase_started_at = now(), phase_ends_at = now() + make_interval(secs => s.dur_lesen)
      where id = a.id returning * into a;
    elsif a.phase = 'lesen' then
      update exam_attempts set phase = 'schreiben', phase_started_at = now(), phase_ends_at = now() + make_interval(secs => s.dur_schreiben)
      where id = a.id returning * into a;
    else
      update exam_attempts set status = 'submitted', submitted_at = now(), submit_reason = 'time_up'
      where id = a.id returning * into a;
    end if;
  end loop;
  return a;
end $function$;

CREATE OR REPLACE FUNCTION public.exam__attempt(p_token text)
 RETURNS exam_attempts
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare a exam_attempts;
begin
  select * into a from exam_attempts where token = p_token and coalesce(p_token,'') <> '';
  if not found then perform exam__err('ATTEMPT_NOT_FOUND'); end if;
  return a;
end $function$;

CREATE OR REPLACE FUNCTION public.exam__err(code text)
 RETURNS void
 LANGUAGE plpgsql
AS $function$ begin raise exception using message = code, errcode = 'P0001'; end $function$;

CREATE OR REPLACE FUNCTION public.exam__raw(p_attempt_id uuid, p_section text)
 RETURNS integer
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select count(*)::int from exam_responses r
  join exam_blocks b on b.id = r.block_id
  join exam_answer_keys k on k.block_id = r.block_id
  where r.attempt_id = p_attempt_id and b.section = p_section and b.kind in ('mc','rf') and r.value = k.correct;
$function$;

CREATE OR REPLACE FUNCTION public.exam__require_admin()
 RETURNS void
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if not public.exam_is_admin() then perform exam__err('NOT_ADMIN'); end if;
end $function$;

CREATE OR REPLACE FUNCTION public.exam__t1_suggest(p_block_id text, p_value text)
 RETURNS jsonb
 LANGUAGE plpgsql
 IMMUTABLE
AS $function$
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
    else ok := false;
  end case;
  return jsonb_build_object('ok', ok, 'note', note);
end $function$;

CREATE OR REPLACE FUNCTION public.exam_admin_adjust_time(p_session_id uuid, p_seconds integer)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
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
  update exam_attempts set phase_ends_at = s.phase_ends_at where session_id = s.id and status = 'active' and phase = 'hoeren';
  return to_jsonb(s);
end $function$;

CREATE OR REPLACE FUNCTION public.exam_admin_attempt(p_attempt_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare a exam_attempts;
begin
  perform exam__require_admin();
  select * into a from exam_attempts where id = p_attempt_id;
  if not found then perform exam__err('ATTEMPT_NOT_FOUND'); end if;
  return jsonb_build_object(
    'attempt', to_jsonb(a) - 'token',
    'session', (select to_jsonb(s) from exam_sessions s where s.id = a.session_id),
    'hoeren_raw', exam__raw(a.id, 'hoeren'), 'lesen_raw', exam__raw(a.id, 'lesen'),
    'items', (select jsonb_agg(jsonb_build_object(
        'id', b.id, 'section', b.section, 'kind', b.kind, 'data', b.data,
        'correct', k.correct, 'value', r.value, 'updated_at', r.updated_at,
        'is_correct', case when b.kind in ('mc','rf') then r.value is not distinct from k.correct end,
        'suggest', case when b.kind in ('field','choice') then exam__t1_suggest(b.id, r.value) end
      ) order by b.section = 'schreiben', b.section = 'lesen', b.position)
      from exam_blocks b
      left join exam_answer_keys k on k.block_id = b.id
      left join exam_responses r on r.block_id = b.id and r.attempt_id = a.id
      where b.scored));
end $function$;

CREATE OR REPLACE FUNCTION public.exam_admin_attempt_action(p_attempt_id uuid, p_action text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  perform exam__require_admin();
  if p_action = 'allow_rejoin' then update exam_attempts set rejoin_allowed = true where id = p_attempt_id;
  elsif p_action = 'reopen' then
    update exam_attempts set status = 'active', submitted_at = null, submit_reason = null,
      phase = 'schreiben', phase_started_at = now(), phase_ends_at = now() + interval '10 minutes' where id = p_attempt_id;
  elsif p_action = 'force_submit' then update exam_attempts set status = 'submitted', submitted_at = now(), submit_reason = 'admin' where id = p_attempt_id and status = 'active';
  elsif p_action = 'delete' then delete from exam_attempts where id = p_attempt_id;
  else perform exam__err('BAD_ACTION');
  end if;
  return jsonb_build_object('ok', true);
end $function$;

CREATE OR REPLACE FUNCTION public.exam_admin_create_session(p_title text, p_code text, p_dur_hoeren integer DEFAULT 1200, p_dur_lesen integer DEFAULT 1500, p_dur_schreiben integer DEFAULT 900, p_max_students integer DEFAULT 6)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare s exam_sessions; c text := upper(trim(coalesce(p_code,'')));
begin
  perform exam__require_admin();
  if c = '' then
    select string_agg(substr('ABCDEFGHJKMNPQRSTUVWXYZ23456789', 1 + floor(random() * 31)::int, 1), '') into c from generate_series(1, 6);
  end if;
  if c !~ '^[A-Z0-9]{4,12}$' then perform exam__err('CODE_FORMAT'); end if;
  if exists (select 1 from exam_sessions where code = c) then perform exam__err('CODE_TAKEN'); end if;
  insert into exam_sessions (title, code, dur_hoeren, dur_lesen, dur_schreiben, max_students, created_by)
  values (coalesce(nullif(trim(p_title),''), 'A1.2 Abschlussprüfung'), c, p_dur_hoeren, p_dur_lesen, p_dur_schreiben, p_max_students, auth.uid())
  returning * into s;
  return to_jsonb(s);
end $function$;

CREATE OR REPLACE FUNCTION public.exam_admin_delete_session(p_session_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  perform exam__require_admin();
  delete from exam_sessions where id = p_session_id;
  return jsonb_build_object('ok', true);
end $function$;

CREATE OR REPLACE FUNCTION public.exam_admin_list_sessions()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  perform exam__require_admin();
  return coalesce((select jsonb_agg(to_jsonb(s) || jsonb_build_object(
      'n_students', (select count(*) from exam_attempts a where a.session_id = s.id),
      'n_submitted', (select count(*) from exam_attempts a where a.session_id = s.id and a.status = 'submitted'))
    order by s.created_at desc) from exam_sessions s), '[]'::jsonb);
end $function$;

CREATE OR REPLACE FUNCTION public.exam_admin_overview(p_session_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare s exam_sessions; x record;
begin
  perform exam__require_admin();
  select * into s from exam_sessions where id = p_session_id;
  if not found then perform exam__err('SESSION_NOT_FOUND'); end if;
  for x in select id from exam_attempts where session_id = s.id and status = 'active' loop
    perform exam__advance(x.id);
  end loop;
  return jsonb_build_object(
    'now', now(), 'session', to_jsonb(s),
    'totals', (select jsonb_object_agg(section, n) from (select section, count(*) n from exam_blocks where scored group by section) t),
    'attempts', coalesce((select jsonb_agg(jsonb_build_object(
        'id', a.id, 'full_name', a.full_name, 'status', a.status, 'joined_at', a.joined_at,
        'phase', a.phase, 'phase_ends_at', a.phase_ends_at,
        'last_seen_at', a.last_seen_at, 'submitted_at', a.submitted_at, 'submit_reason', a.submit_reason,
        'rejoin_allowed', a.rejoin_allowed, 'graded', a.schreiben_t1 is not null and a.schreiben_t2 is not null,
        'answered', (select jsonb_object_agg(sec, n) from (
            select b.section sec, count(r.block_id) n from exam_blocks b
            left join exam_responses r on r.block_id = b.id and r.attempt_id = a.id
            where b.scored group by b.section) t),
        'missing', (select jsonb_object_agg(sec, nums) from (
            select b.section sec, jsonb_agg((b.data->>'num')::int order by b.position) nums from exam_blocks b
            where b.scored and not exists (select 1 from exam_responses r where r.block_id = b.id and r.attempt_id = a.id)
            group by b.section) t),
        'hoeren_raw', exam__raw(a.id, 'hoeren'), 'lesen_raw', exam__raw(a.id, 'lesen')
      ) order by a.joined_at) from exam_attempts a where a.session_id = s.id), '[]'::jsonb));
end $function$;

CREATE OR REPLACE FUNCTION public.exam_admin_results(p_session_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  perform exam__require_admin();
  return coalesce((select jsonb_agg(row_to_json(t)::jsonb order by t.joined_at) from (
      select a.id, a.full_name, a.status, a.joined_at, a.submitted_at,
        exam__raw(a.id,'hoeren') as hoeren_raw, round(exam__raw(a.id,'hoeren') * 25.0 / 15, 1) as hoeren,
        exam__raw(a.id,'lesen') as lesen_raw, round(exam__raw(a.id,'lesen') * 25.0 / 15, 1) as lesen,
        a.schreiben_t1, a.schreiben_t2,
        case when a.schreiben_t1 is not null and a.schreiben_t2 is not null
             then round((a.schreiben_t1 + a.schreiben_t2) * 25.0 / 15, 1) end as schreiben,
        a.sprechen,
        case when a.schreiben_t1 is not null and a.schreiben_t2 is not null and a.sprechen is not null
             then round(exam__raw(a.id,'hoeren') * 25.0 / 15, 1) + round(exam__raw(a.id,'lesen') * 25.0 / 15, 1)
                + round((a.schreiben_t1 + a.schreiben_t2) * 25.0 / 15, 1) + a.sprechen end as total,
        a.teacher_note,
        (select jsonb_object_agg(r.block_id, r.value) from exam_responses r where r.attempt_id = a.id) as answers
      from exam_attempts a where a.session_id = p_session_id) t), '[]'::jsonb);
end $function$;

CREATE OR REPLACE FUNCTION public.exam_admin_save_grades(p_attempt_id uuid, p_t1 numeric, p_t1_detail jsonb, p_t2 numeric, p_t2_detail jsonb, p_sprechen numeric, p_note text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare a exam_attempts;
begin
  perform exam__require_admin();
  update exam_attempts set schreiben_t1 = p_t1, schreiben_t1_detail = p_t1_detail,
    schreiben_t2 = p_t2, schreiben_t2_detail = p_t2_detail, sprechen = p_sprechen,
    teacher_note = p_note, graded_at = now()
  where id = p_attempt_id returning * into a;
  if not found then perform exam__err('ATTEMPT_NOT_FOUND'); end if;
  return to_jsonb(a) - 'token';
end $function$;

CREATE OR REPLACE FUNCTION public.exam_admin_set_phase(p_session_id uuid, p_phase text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare s exam_sessions;
begin
  perform exam__require_admin();
  select * into s from exam_sessions where id = p_session_id for update;
  if not found then perform exam__err('SESSION_NOT_FOUND'); end if;
  if p_phase = 'hoeren' then
    if s.phase <> 'lobby' then perform exam__err('BAD_PHASE'); end if;
    update exam_sessions set phase = 'hoeren', phase_started_at = now(), phase_ends_at = now() + make_interval(secs => s.dur_hoeren)
    where id = s.id returning * into s;
    update exam_attempts set phase = 'hoeren', phase_started_at = s.phase_started_at, phase_ends_at = s.phase_ends_at
    where session_id = s.id and status = 'active' and phase = 'lobby';
  elsif p_phase = 'finished' then
    update exam_sessions set phase = 'finished', phase_ends_at = null where id = s.id returning * into s;
    update exam_attempts set status = 'submitted', submitted_at = now(), submit_reason = 'session_finished'
    where session_id = s.id and status = 'active';
  else
    perform exam__err('BAD_PHASE');
  end if;
  return to_jsonb(s);
end $function$;

CREATE OR REPLACE FUNCTION public.exam_is_admin()
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select exists (select 1 from public.exam_admins where user_id = auth.uid());
$function$;

CREATE OR REPLACE FUNCTION public.exam_join(p_code text, p_name text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  nm text := regexp_replace(trim(coalesce(p_name,'')), '\s+', ' ', 'g');
  s exam_sessions; a exam_attempts; n int;
  tok text := replace(gen_random_uuid()::text, '-', '') || replace(gen_random_uuid()::text, '-', '');
begin
  if char_length(nm) < 2 or char_length(nm) > 80 then perform exam__err('NAME_REQUIRED'); end if;
  select * into s from exam_sessions where code = upper(trim(coalesce(p_code,''))) for update;
  if not found then perform exam__err('CODE_INVALID'); end if;

  select * into a from exam_attempts where session_id = s.id and lower(full_name) = lower(nm);
  if found then
    if a.rejoin_allowed then
      update exam_attempts set token = tok, rejoin_allowed = false, last_seen_at = now() where id = a.id;
      return jsonb_build_object('token', tok, 'rejoined', true);
    end if;
    perform exam__err('NAME_TAKEN');
  end if;

  if s.phase = 'finished' then perform exam__err('SESSION_FINISHED'); end if;
  select count(*) into n from exam_attempts where session_id = s.id;
  if n >= s.max_students then perform exam__err('SESSION_FULL'); end if;

  insert into exam_attempts (session_id, token, full_name) values (s.id, tok, nm);
  return jsonb_build_object('token', tok);
end $function$;

CREATE OR REPLACE FUNCTION public.exam_next(p_token text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare a exam_attempts; s exam_sessions;
begin
  a := exam__attempt(p_token);
  a := exam__advance(a.id);
  if a.status <> 'active' then perform exam__err('ALREADY_SUBMITTED'); end if;
  select * into s from exam_sessions where id = a.session_id;
  if s.phase = 'finished' then perform exam__err('SESSION_FINISHED'); end if;
  if a.phase = 'hoeren' then
    update exam_attempts set phase = 'lesen', phase_started_at = now(), phase_ends_at = now() + make_interval(secs => s.dur_lesen) where id = a.id;
  elsif a.phase = 'lesen' then
    update exam_attempts set phase = 'schreiben', phase_started_at = now(), phase_ends_at = now() + make_interval(secs => s.dur_schreiben) where id = a.id;
  else
    perform exam__err('NO_NEXT');
  end if;
  return jsonb_build_object('ok', true);
end $function$;

CREATE OR REPLACE FUNCTION public.exam_save(p_token text, p_values jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare a exam_attempts; s exam_sessions; k text; v text; b exam_blocks; n int := 0;
begin
  a := exam__attempt(p_token);
  if a.status <> 'active' then perform exam__err('ALREADY_SUBMITTED'); end if;
  select * into s from exam_sessions where id = a.session_id;
  if s.phase = 'finished' or a.phase not in ('hoeren','lesen','schreiben') then perform exam__err('PHASE_CLOSED'); end if;
  if now() > a.phase_ends_at + interval '20 seconds' then perform exam__err('PHASE_CLOSED'); end if;
  if jsonb_typeof(p_values) <> 'object' then perform exam__err('BAD_INPUT'); end if;
  for k, v in select key, value from jsonb_each_text(p_values) loop
    select * into b from exam_blocks where id = k;
    if not found or not b.scored then perform exam__err('BAD_QUESTION'); end if;
    if b.section <> a.phase then perform exam__err('WRONG_SECTION'); end if;
    v := coalesce(v, '');
    if char_length(v) > 3000 then perform exam__err('TOO_LONG'); end if;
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
end $function$;

CREATE OR REPLACE FUNCTION public.exam_section(p_token text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare a exam_attempts; s exam_sessions;
begin
  a := exam__attempt(p_token);
  select * into s from exam_sessions where id = a.session_id;
  if a.status <> 'active' or s.phase = 'finished' or a.phase not in ('hoeren','lesen','schreiben') then
    return jsonb_build_object('section', null, 'blocks', '[]'::jsonb, 'responses', '{}'::jsonb, 'images', '{}'::jsonb);
  end if;
  return jsonb_build_object(
    'section', a.phase,
    'blocks', coalesce((select jsonb_agg(jsonb_build_object('id', b.id, 'kind', b.kind, 'scored', b.scored, 'data', b.data) order by b.position)
      from exam_blocks b where b.section = a.phase), '[]'::jsonb),
    'responses', coalesce((select jsonb_object_agg(r.block_id, r.value)
      from exam_responses r join exam_blocks b on b.id = r.block_id
      where r.attempt_id = a.id and b.section = a.phase), '{}'::jsonb),
    'images', coalesce((select jsonb_object_agg(x.path, 'data:' || x.mime || ';base64,' || translate(encode(x.data, 'base64'), E'\n', ''))
      from exam_assets x where split_part(x.path, '/', 1) = a.phase), '{}'::jsonb));
end $function$;

CREATE OR REPLACE FUNCTION public.exam_state(p_token text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare a exam_attempts; s exam_sessions;
begin
  a := exam__attempt(p_token);
  a := exam__advance(a.id);
  update exam_attempts set last_seen_at = now() where id = a.id;
  select * into s from exam_sessions where id = a.session_id;
  return jsonb_build_object(
    'now', now(), 'title', s.title, 'code', s.code,
    'phase', case when s.phase = 'finished' then 'finished' else a.phase end,
    'phase_started_at', a.phase_started_at, 'phase_ends_at', a.phase_ends_at,
    'phase_open', a.phase in ('hoeren','lesen','schreiben') and now() < a.phase_ends_at,
    'name', a.full_name, 'status', a.status, 'submitted_at', a.submitted_at);
end $function$;

CREATE OR REPLACE FUNCTION public.exam_submit(p_token text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare a exam_attempts; s exam_sessions;
begin
  a := exam__attempt(p_token);
  if a.status = 'submitted' then return jsonb_build_object('status', 'submitted', 'submitted_at', a.submitted_at); end if;
  select * into s from exam_sessions where id = a.session_id;
  if a.phase <> 'schreiben' and s.phase <> 'finished' then perform exam__err('SUBMIT_NOT_YET'); end if;
  update exam_attempts set status = 'submitted', submitted_at = now(), submit_reason = 'student' where id = a.id returning * into a;
  return jsonb_build_object('status', 'submitted', 'submitted_at', a.submitted_at);
end $function$;

CREATE OR REPLACE FUNCTION public.exam_whoami()
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select jsonb_build_object('is_admin', public.exam_is_admin(), 'uid', auth.uid());
$function$;

grant execute on function public.exam_next(text) to anon, authenticated;