import { adminDb } from '../lib/supabase';
import { rpc } from '../lib/rpc';

import { SECTION_SHORT } from '../lib/format';

const PREFIX = { hoeren: 'H', grammatik: 'G', lesen: 'L', schreiben: 'S' };

async function collect(session, exam) {
  const sections = exam?.sections || ['hoeren', 'lesen', 'schreiben'];
  const [results, blocksRes, keysRes] = await Promise.all([
    rpc(adminDb, 'exam_admin_results', { p_session_id: session.id }),
    adminDb.from('exam_blocks').select('id, exam_id, section, position, kind, data, scored').eq('exam_id', session.exam_id || 'a12').eq('scored', true).order('position'),
    adminDb.from('exam_answer_keys').select('block_id, correct'),
  ]);
  if (blocksRes.error) throw blocksRes.error;
  if (keysRes.error) throw keysRes.error;
  const blocks = blocksRes.data.sort((x, y) => sections.indexOf(x.section) - sections.indexOf(y.section) || x.position - y.position);
  const keys = Object.fromEntries(keysRes.data.map((k) => [k.block_id, k.correct]));
  const n = (v) => (v === null || v === undefined ? '' : Number(v));
  const mcSecs = sections.filter((k) => k !== 'schreiben');

  const scoreHead = ['Họ tên', 'Trạng thái', 'Nộp lúc',
    ...mcSecs.flatMap((k) => [`${SECTION_SHORT[k]} (câu đúng)`, `${SECTION_SHORT[k]} (/25)`]),
    'Schreiben T1', 'Schreiben T2 (/10)', 'Schreiben (/25)', 'Sprechen (/25)', 'Tổng (/100)', 'Ghi chú'];
  const scoreRows = results.map((r) => {
    const sc = r.scores || {};
    const get = (k) => (sc.sections || []).find((x) => x.section === k) || {};
    return [
      r.full_name, r.status === 'submitted' ? 'Đã nộp' : 'Đang làm', r.submitted_at ? new Date(r.submitted_at).toLocaleString('vi-VN') : '',
      ...mcSecs.flatMap((k) => [`${get(k).raw ?? 0}/${get(k).total ?? 0}`, n(get(k).points)]),
      n(r.schreiben_t1), n(r.schreiben_t2), n(sc.schreiben), n(sc.sprechen), n(sc.total), r.teacher_note || '',
    ];
  });

  const qHead = ['Họ tên', ...blocks.map((b) => `${PREFIX[b.section]}${b.data.num}`)];
  const keyRow = ['ĐÁP ÁN', ...blocks.map((b) => (b.kind === 'essay' ? '(GV chấm)' : keys[b.id] || ''))];
  const ansRows = results.map((r) => [r.full_name, ...blocks.map((b) => r.answers?.[b.id] ?? '')]);
  return { scoreHead, scoreRows, qHead, keyRow, ansRows, blocks };
}

function fileBase(session) {
  const d = new Date().toISOString().slice(0, 10);
  return `ket-qua_${session.code}_${d}`;
}

function download(blob, name) {
  const a = document.createElement('a');
  a.href = URL.createObjectURL(blob);
  a.download = name;
  document.body.appendChild(a);
  a.click();
  a.remove();
  setTimeout(() => URL.revokeObjectURL(a.href), 2000);
}

export async function exportCsv(session, exam) {
  const { scoreHead, scoreRows } = await collect(session, exam);
  const esc = (v) => {
    const s = String(v ?? '');
    return /[",;\n]/.test(s) ? `"${s.replace(/"/g, '""')}"` : s;
  };
  const csv = [scoreHead, ...scoreRows].map((r) => r.map(esc).join(',')).join('\r\n');
  download(new Blob(['﻿' + csv], { type: 'text/csv;charset=utf-8' }), `${fileBase(session)}.csv`);
}

export async function exportXlsx(session, exam) {
  const XLSX = await import('xlsx');
  const { scoreHead, scoreRows, qHead, keyRow, ansRows, blocks } = await collect(session, exam);
  const wb = XLSX.utils.book_new();
  const ws1 = XLSX.utils.aoa_to_sheet([scoreHead, ...scoreRows]);
  ws1['!cols'] = scoreHead.map((h, i) => ({ wch: i === 0 ? 26 : i === scoreHead.length - 1 ? 40 : 14 }));
  XLSX.utils.book_append_sheet(wb, ws1, 'Diem');
  const ws2 = XLSX.utils.aoa_to_sheet([qHead, keyRow, ...ansRows]);
  ws2['!cols'] = qHead.map((h, i) => ({ wch: i === 0 ? 26 : blocks[i - 1]?.kind === 'essay' ? 60 : 8 }));
  XLSX.utils.book_append_sheet(wb, ws2, 'Bai lam');
  XLSX.writeFile(wb, `${fileBase(session)}.xlsx`);
}
