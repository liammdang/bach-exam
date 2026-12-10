import { useMemo, useState } from 'react';
import { Navigate, useNavigate } from 'react-router-dom';
import { useExam } from '../lib/useExam';
import { loadAttempt, clearAttempt } from '../lib/localStore';
import { SECTION_LABEL, SECTION_SHORT, SECTION_HINT, mmss, timeOf } from '../lib/format';
import { friendly } from '../lib/errors';
import { Logo, SourceNote } from '../components/Brand';
import { Block } from '../components/Blocks';
import { Banner, Button, Modal, Spinner } from '../components/ui';

export default function ExamPage() {
  const saved = loadAttempt();
  if (!saved?.token) return <Navigate to="/" replace />;
  return <Exam token={saved.token} />;
}

function Stepper({ phase, sections, progress, onGo, busy }) {
  const doneAll = phase === 'finished';
  return (
    <ol className="hidden items-center gap-1 md:flex">
      {sections.map((key, i) => {
        const active = key === phase;
        const p = progress?.[key];
        const full = p && p.total > 0 && p.answered >= p.total;
        return (
          <li key={key} className="flex items-center gap-1">
            {i > 0 && <span className="mx-1 h-px w-6 bg-line" />}
            <button type="button" disabled={!onGo || active || busy || doneAll} onClick={() => onGo(key)}
              title={active ? 'Phần đang làm' : `Chuyển sang phần ${SECTION_SHORT[key]}`}
              className={`rounded-full px-3 py-1 text-sm font-semibold transition ${active ? 'bg-forest text-white' : full ? 'bg-lime-soft text-forest hover:bg-lime' : 'text-forest-500 hover:bg-paper hover:text-forest'} disabled:cursor-default`}>
              {full && !active ? '✓ ' : ''}{SECTION_SHORT[key]}
            </button>
          </li>
        );
      })}
    </ol>
  );
}

function Timer({ remaining, open }) {
  if (remaining === null) return null;
  const low = remaining < 2 * 60 * 1000;
  const over = remaining <= 0 || !open;
  return (
    <div className={`rounded-lg px-3.5 py-1.5 text-lg font-bold tabular-nums ${over ? 'bg-paper text-forest-500' : low ? 'bg-alert-soft text-alert' : 'bg-bblue-50 text-bblue'}`}
      title="Thời gian còn lại của cả bài">
      {over ? 'Hết giờ' : mmss(remaining)}
    </div>
  );
}

function SaveStatus({ save, online, pendingCount }) {
  if (!online) return <span className="text-alert">● Mất kết nối, bài vẫn được giữ trên máy và sẽ tự gửi lại</span>;
  if (save.status === 'saving' || save.status === 'dirty' || pendingCount) return <span className="text-forest-500">● Đang lưu…</span>;
  if (save.status === 'saved') return <span className="text-forest">✓ Đã lưu lúc {timeOf(save.at)}</span>;
  if (save.status === 'locked') return <span className="text-forest-500">{save.msg}</span>;
  return <span className="text-forest-500">Đáp án tự lưu khi bạn chọn</span>;
}

function Exam({ token }) {
  const nav = useNavigate();
  const ex = useExam(token);
  const { state, section, answers, images, locked } = ex;
  const [confirm, setConfirm] = useState(false);
  const [navBusy, setNavBusy] = useState(false);
  const [navErr, setNavErr] = useState('');
  const [submitErr, setSubmitErr] = useState('');
  const [submitting, setSubmitting] = useState(false);

  const scored = useMemo(() => (section?.blocks || []).filter((b) => b.scored), [section]);
  const answeredCount = scored.filter((b) => (answers[b.id] || '').trim() !== '').length;
  const missing = scored.filter((b) => (answers[b.id] || '').trim() === '');

  function goto(id) {
    document.getElementById(`q-${id}`)?.scrollIntoView({ behavior: 'smooth', block: 'start' });
  }

  async function go(sec) {
    if (navBusy) return;
    setNavBusy(true);
    setNavErr('');
    try {
      await ex.goto(sec);
    } catch (e) {
      setNavErr(friendly(e));
    } finally {
      setNavBusy(false);
    }
  }

  async function doSubmit() {
    setSubmitting(true);
    setSubmitErr('');
    try {
      await ex.submit();
      setConfirm(false);
    } catch (e) {
      setSubmitErr(friendly(e));
    } finally {
      setSubmitting(false);
    }
  }

  if (ex.fatal) {
    return (
      <Shell state={state}>
        <Center>
          <Banner tone="warn">{ex.fatal}</Banner>
          <Button variant="ghost" className="mt-4" onClick={() => { clearAttempt(); nav('/'); }}>Về trang đầu</Button>
        </Center>
      </Shell>
    );
  }
  if (!state) return <Shell><Center><Spinner label="Đang kết nối phòng thi…" /></Center></Shell>;
  const secs = state.sections || ['hoeren', 'lesen', 'schreiben'];
  const lastSec = secs[secs.length - 1];
  // tiến độ từng phần: server + phần đang mở tính theo máy (kể cả đáp án chưa gửi)
  const progressLive = { ...(state.progress || {}) };
  if (section && secs.includes(state.phase)) progressLive[state.phase] = { answered: answeredCount, total: scored.length };
  const missAll = secs.map((k) => [k, (progressLive[k]?.total || 0) - (progressLive[k]?.answered || 0)]).filter(([, n]) => n > 0);

  const header = (
    <header className="sticky top-0 z-30 border-b border-line bg-white">
      <div className="mx-auto flex h-[68px] max-w-[1280px] items-center justify-between gap-4 px-8">
        <div className="flex items-center gap-4">
          <Logo className="h-8" />
          <span className="hidden h-6 w-px bg-line lg:block" />
          <span className="hidden font-display text-[15px] font-bold text-forest lg:block">{state.title}</span>
        </div>
        <Stepper phase={state.phase} sections={secs} progress={progressLive} onGo={state.status === 'active' && secs.includes(state.phase) && !locked ? go : null} busy={navBusy} />
        <div className="flex items-center gap-3">
          <span className="hidden text-sm text-forest-500 sm:block">{state.name}</span>
          {state.status === 'active' && secs.includes(state.phase) && <Timer remaining={ex.remaining} open={state.phase_open} />}
        </div>
      </div>
      {!ex.online && <div className="bg-alert-soft py-1.5 text-center text-sm text-alert">Mất kết nối mạng. Đáp án vẫn được giữ trên máy và sẽ tự gửi khi có mạng lại, đừng đóng trình duyệt.</div>}
    </header>
  );

  if (state.status === 'submitted' || state.phase === 'finished') {
    return (
      <Shell header={header}>
        <Center>
          <div className="text-center">
            <div className="mx-auto flex h-14 w-14 items-center justify-center rounded-full bg-lime text-2xl text-forest">✓</div>
            <h1 className="mt-5 font-display text-3xl font-extrabold text-bblue">Bài thi đã được nộp</h1>
            <p className="mt-3 text-forest">
              Cảm ơn {state.name}. {state.submitted_at ? `Bài nộp lúc ${timeOf(state.submitted_at)}.` : ''} Cô sẽ chấm và báo kết quả sau.
            </p>
            <p className="mt-1 text-sm text-forest-500">Bạn có thể đóng trang này.</p>
          </div>
        </Center>
      </Shell>
    );
  }

  if (state.phase === 'lobby') {
    return (
      <Shell header={header}>
        <Center>
          <div className="text-center">
            <Spinner label="" />
            <h1 className="mt-4 font-display text-3xl font-extrabold text-bblue">Chờ cô bắt đầu bài thi</h1>
            <p className="mt-3 text-forest">Xin chào {state.name}, bạn đã vào phòng thi <b className="tracking-[0.14em]">{state.code}</b>.</p>
            <p className="mt-1 text-sm text-forest-500">Trang sẽ tự chuyển sang phần {SECTION_SHORT[secs[0]]} khi cô bấm bắt đầu.{secs[0] === 'hoeren' ? ' Hãy chuẩn bị tai nghe và vào Google Meet/Zoom.' : ''}</p>
          </div>
        </Center>
      </Shell>
    );
  }

  const sec = { key: state.phase, label: SECTION_LABEL[state.phase] };
  const nk = secs[secs.indexOf(state.phase) + 1];
  const pk = secs[secs.indexOf(state.phase) - 1];
  const nextSec = nk ? { key: nk, label: SECTION_SHORT[nk] } : null;
  const timeUp = locked;

  return (
    <Shell header={header}>
      <div className="mx-auto grid max-w-[1240px] gap-8 px-5 py-6 lg:grid-cols-[230px_1fr]">
        <aside className="lg:sticky lg:top-24 lg:self-start">
          <div className="rounded-xl border border-line bg-white p-4">
            <div className="flex items-baseline justify-between">
              <h3 className="font-display text-lg font-bold">{sec?.label}</h3>
              <span className="text-sm text-forest-500">{answeredCount}/{scored.length}</span>
            </div>
            <div className="mt-1 h-1.5 overflow-hidden rounded-full bg-paper">
              <div className="h-full bg-lime-dark transition-all" style={{ width: `${scored.length ? (answeredCount / scored.length) * 100 : 0}%` }} />
            </div>
            <div className="mt-4 grid grid-cols-5 gap-1.5">
              {scored.map((b) => {
                const done = (answers[b.id] || '').trim() !== '';
                return (
                  <button key={b.id} type="button" onClick={() => goto(b.id)}
                    title={done ? 'Đã trả lời' : 'Chưa trả lời'}
                    className={`h-9 rounded-md text-sm font-semibold transition ${done ? 'bg-forest text-white' : 'border border-line bg-white text-forest hover:border-forest-300'}`}>
                    {b.data.num}
                  </button>
                );
              })}
            </div>
            <div className="mt-3 flex items-center gap-4 text-xs text-forest-500">
              <span className="flex items-center gap-1.5"><span className="h-3 w-3 rounded-sm bg-forest" />Đã làm</span>
              <span className="flex items-center gap-1.5"><span className="h-3 w-3 rounded-sm border border-line" />Chưa làm</span>
            </div>
            {missing.length > 0 && !timeUp && (
              <button type="button" onClick={() => goto(missing[0].id)} className="mt-4 w-full rounded-md bg-paper py-2 text-sm font-medium text-forest hover:bg-cream">
                Đến câu chưa làm ({missing[0].data.num})
              </button>
            )}
            <div className="mt-4 border-t border-line pt-3 text-xs leading-relaxed">
              <SaveStatus save={ex.save} online={ex.online} pendingCount={ex.pendingCount} />
            </div>
          </div>
          {nextSec && (
            <Button variant="primary" className="mt-4 w-full py-3" disabled={navBusy || timeUp} onClick={() => go(nk)}>Sang phần {nextSec.label} →</Button>
          )}
          {pk && (
            <Button variant="ghost" className="mt-2 w-full py-2.5" disabled={navBusy || timeUp} onClick={() => go(pk)}>← Quay lại phần {SECTION_SHORT[pk]}</Button>
          )}
          <Button variant="blue" className={`${nextSec ? 'mt-2' : 'mt-4'} w-full py-3`} disabled={timeUp} onClick={() => setConfirm(true)}>Nộp bài</Button>
          {navErr && <Banner tone="warn" className="mt-3">{navErr}</Banner>}
          <p className="mt-3 text-xs leading-relaxed text-forest-500">Đồng hồ tính chung cho cả bài. Bạn có thể chuyển qua lại giữa các phần bất cứ lúc nào.</p>
        </aside>

        <main className="min-w-0 space-y-4 pb-24">
          <div className="border-b border-line pb-4">
            <div className="flex flex-wrap items-baseline justify-between gap-2">
              <h1 className="font-display text-[34px] font-extrabold leading-none tracking-tight text-forest">{sec?.label}</h1>
              <span className="text-sm text-forest-500">
                {state.phase === lastSec ? SECTION_HINT[state.phase] : `${SECTION_HINT[state.phase]} Làm xong thì bấm "Sang phần ${nextSec?.label}".`}
              </span>
            </div>
          </div>
          {timeUp && (
            <Banner tone="info">
              Đã hết giờ làm bài, đáp án đã được ghi nhận. Bài sẽ được nộp tự động.
            </Banner>
          )}
          {!section ? (
            <div className="py-16"><Spinner label="Đang tải đề…" /></div>
          ) : (
            section.blocks.map((b) => (
              <Block key={b.id} block={b} value={answers[b.id]} images={images} locked={timeUp} onChange={ex.setAnswer} />
            ))
          )}
          <SourceNote className="pt-8" />
        </main>
      </div>

      <Modal open={confirm} title="Nộp bài?" onClose={() => !submitting && setConfirm(false)}
        actions={<>
          <Button variant="ghost" disabled={submitting} onClick={() => setConfirm(false)}>Làm tiếp</Button>
          <Button variant="blue" disabled={submitting} onClick={doSubmit}>{submitting ? 'Đang nộp…' : 'Nộp bài'}</Button>
        </>}>
        {missAll.length > 0
          ? <p>Bài còn câu chưa làm: {missAll.map(([k, n]) => <span key={k} className="mr-2 inline-block"><b>{SECTION_SHORT[k]}</b> {n} câu</span>)}</p>
          : <p>Bạn đã làm đủ tất cả các phần.</p>}
        <p className="mt-2">Sau khi nộp, bạn sẽ không sửa được bài nữa.</p>
        {submitErr && <Banner tone="warn" className="mt-3">{submitErr}</Banner>}
      </Modal>
    </Shell>
  );
}

function Shell({ header, children }) {
  return <div className="min-h-screen bg-paper">{header}{children}</div>;
}
function Center({ children }) {
  return <div className="mx-auto flex min-h-[70vh] max-w-lg flex-col items-center justify-center px-6">{children}</div>;
}
