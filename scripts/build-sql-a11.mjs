// Sinh SQL đề A1.1 cho database đang chạy (chỉ thêm/cập nhật đề a11, không đụng đề A1.2)
import { readFileSync, writeFileSync, readdirSync, unlinkSync } from 'node:fs';
const root = new URL('../exam-content/a11/', import.meta.url);
const sup = (f) => new URL('../supabase/' + f, import.meta.url);
const q = (s) => "'" + String(s).replace(/'/g, "''") + "'";
const e = JSON.parse(readFileSync(new URL('exam.json', root)));
const ids = e.blocks.map((b) => b.id);
const L = [`-- BƯỚC 2: nội dung đề ${e.title} + đáp án. File có đáp án: không chia sẻ cho học viên.`, `-- Nguồn: ${e.source}`, 'begin;',
  `insert into public.exam_exams (id, title, sections, durations) values (${q(e.id)}, ${q(e.title)}, ${q('{' + e.sections.join(',') + '}')}, ${q(JSON.stringify(e.durations))}::jsonb) on conflict (id) do update set title = excluded.title, sections = excluded.sections, durations = excluded.durations;`,
  `delete from public.exam_answer_keys k using public.exam_blocks b where b.id = k.block_id and b.exam_id = ${q(e.id)};`,
  `delete from public.exam_blocks where exam_id = ${q(e.id)} and id not in (${ids.map(q).join(',')}) and not exists (select 1 from public.exam_responses r where r.block_id = exam_blocks.id);`];
e.blocks.forEach((b, i) => L.push(`insert into public.exam_blocks (id, exam_id, section, position, kind, data) values (${q(b.id)}, ${q(e.id)}, ${q(b.section)}, ${(i + 1) * 10}, ${q(b.kind)}, ${q(JSON.stringify(b.data))}::jsonb) on conflict (id) do update set exam_id = excluded.exam_id, section = excluded.section, position = excluded.position, kind = excluded.kind, data = excluded.data;`));
for (const [id, v] of Object.entries(e.answer_key)) L.push(`insert into public.exam_answer_keys (block_id, correct) values (${q(id)}, ${q(v)});`);
const assets = [];
for (const sec of readdirSync(new URL('assets/', root)).sort())
  for (const f of readdirSync(new URL(`assets/${sec}/`, root)).sort()) assets.push({ sec, path: `${e.id}/${sec}/${f}`, file: new URL(`assets/${sec}/${f}`, root) });
L.push(`delete from public.exam_assets where exam_id = ${q(e.id)} and path not in (${assets.map((a) => q(a.path)).join(',')});`);
L.push('commit;', `select 'Bước 2 xong: đề ${e.id} có ' || (select count(*) from public.exam_blocks where exam_id = ${q(e.id)}) || ' khối, ' || (select count(*) from public.exam_answer_keys k join public.exam_blocks b on b.id = k.block_id where b.exam_id = ${q(e.id)}) || ' đáp án' as ket_qua;`);
writeFileSync(sup('06_de_A11.sql'), L.join('\n') + '\n');
for (const f of readdirSync(sup('.'))) if (/^07_anh_A11/.test(f)) unlinkSync(sup(f));
const rows = assets.map((a) => `insert into public.exam_assets (path, exam_id, section, mime, data) values ('${a.path}', '${e.id}', '${a.sec}', 'image/webp', decode('${readFileSync(a.file).toString('base64')}', 'base64')) on conflict (path) do update set exam_id = excluded.exam_id, section = excluded.section, data = excluded.data, mime = excluded.mime;`);
const chunks = [[]];
for (const r of rows) { const c = chunks[chunks.length - 1]; if (c.join('').length + r.length > 250000 && c.length) chunks.push([r]); else c.push(r); }
chunks.forEach((c, i) => writeFileSync(sup(`07_anh_A11_${i + 1}_of_${chunks.length}.sql`), [
  `-- BƯỚC 3 (file ${i + 1}/${chunks.length}): ảnh đề A1.1`, 'begin;', ...c, 'commit;',
  `select 'Đề A1.1 đã có ' || count(*) || '/${rows.length} ảnh' as ket_qua from public.exam_assets where exam_id = '${e.id}';`].join('\n') + '\n'));
console.log(ids.length, 'khối ·', rows.length, 'ảnh trong', chunks.length, 'file');
