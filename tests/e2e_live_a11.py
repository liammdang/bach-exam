"""Đề A1.1 trên bản đang chạy: cô bấm bắt đầu 1 lần, học viên tự sang phần, hết giờ tự chuyển/tự nộp."""
import json, os, re, subprocess, sys
from playwright.sync_api import sync_playwright, expect

BASE = os.environ.get('BASE', 'http://localhost:5173')
SHOTS = os.environ.get('SHOTS', '/home/claude/shots_live_a11')
os.makedirs(SHOTS, exist_ok=True)
HERE = os.path.dirname(__file__)
EXAM = json.load(open(os.path.join(HERE, '..', 'exam-content', 'a11', 'exam.json')))
KEY = EXAM['answer_key']
NAMES = ['Nguyễn Minh Anh', 'Trần Bảo Ngọc', 'Lê Hoàng Phúc', 'Phạm Thu Hà', 'Đỗ Quang Huy', 'Vũ Khánh Linh']
CODE = 'A11T26'
G = [f'A11_G{i:02d}' for i in range(1, 23)]
L = [f'A11_L{i:02d}' for i in range(1, 9)]
results = []

def check(name, cond, extra=''):
    results.append((name, bool(cond), extra))
    print(('PASS ' if cond else 'FAIL ') + name + (f' — {extra}' if extra else ''), flush=True)

def opts(q):
    b = next(x for x in EXAM['blocks'] if x['id'] == q)
    return [o['key'] for o in b['data']['options']] if 'options' in b['data'] else ['R', 'F']

def wrong(q):
    return next(o for o in opts(q) if o != KEY[q])

# Học viên i: sai i câu cuối mỗi phần; học viên 6 bỏ trống 2 câu cuối
def planned(i, qs):
    out = {}
    for j, q in enumerate(qs):
        if i == 5 and j >= len(qs) - 2:
            continue
        out[q] = KEY[q] if j < len(qs) - i else wrong(q)
    return out

def answer(page, q, v):
    sec = page.locator(f'#q-{q}')
    sec.scroll_into_view_if_needed()
    if v in ('R', 'F'):
        sec.get_by_role('button', name='Richtig' if v == 'R' else 'Falsch', exact=True).click()
    else:
        sec.locator('button').nth(opts(q).index(v)).click()

def wait_saved(page, timeout=20000):
    page.wait_for_function("() => { const a = JSON.parse(localStorage.getItem('bach-exam-attempt') || 'null'); if (!a) return true; return !Object.keys(JSON.parse(localStorage.getItem('bach-exam-pending-' + a.token.slice(0, 16)) || '{}')).length; }", timeout=timeout)

def admin_rpc(page, fn, args):
    return page.evaluate("""async ([fn, args]) => {
      const s = JSON.parse(localStorage.getItem('bach-exam-admin'));
      const r = await fetch(window.__SB_URL + '/rest/v1/rpc/' + fn, {method:'POST', headers:{'content-type':'application/json', apikey: window.__SB_KEY, authorization: 'Bearer ' + s.access_token}, body: JSON.stringify(args)});
      return {status: r.status, body: await r.json().catch(() => null)};
    }""", [fn, args])

def db(sql):
    return subprocess.run(['psql', '-h', '/tmp', '-p', '54329', '-U', 'postgres', '-d', 'bach', '-tAc', sql], capture_output=True, text=True).stdout.strip()

env = dict(l.strip().split('=', 1) for l in open(os.path.join(HERE, '..', '.env.local')) if '=' in l)
INIT = f"window.__SB_URL = {json.dumps(env['VITE_SUPABASE_URL'])}; window.__SB_KEY = {json.dumps(env['VITE_SUPABASE_ANON_KEY'])};"
ESSAY = 'Lieber Paul,\nich habe eine neue Wohnung. Sie ist groß und hell und hat drei Zimmer. Die Küche ist sehr schön. Hast du am Samstag Zeit? Komm doch zu mir!\nViele Grüße\n'

with sync_playwright() as p:
    browser = p.chromium.launch()
    errors = []
    actx = browser.new_context(viewport={'width': 1440, 'height': 900}, accept_downloads=True)
    actx.add_init_script(INIT)
    admin = actx.new_page()
    admin.on('pageerror', lambda e: errors.append(('admin', str(e))))
    admin.goto(f'{BASE}/admin')
    admin.fill('input[type=email]', 'gv@bach.test')
    admin.fill('input[type=password]', 'matkhau123')
    admin.click('button[type=submit]')
    expect(admin.get_by_text('Tạo buổi thi mới')).to_be_visible()
    admin.get_by_role('button', name=re.compile('^A1.1')).click()
    expect(admin.locator('form input').nth(0)).to_have_value('A1.1 Abschlussprüfung')
    check('Chọn đề A1.1: hiện 3 ô thời gian Grammatik/Lesen/Schreiben', admin.get_by_text('Grammatik (phút)').is_visible())
    admin.screenshot(path=f'{SHOTS}/01_tao_buoi_a11.png')
    admin.locator('form input').nth(1).fill(CODE)
    admin.get_by_role('button', name='Tạo buổi thi').click()
    admin.wait_for_url(re.compile(r'/admin/buoi/'))
    session_id = admin.url.rsplit('/', 1)[1]
    check('Tạo buổi thi A1.1', db(f"select exam_id from exam_sessions where code='{CODE}'") == 'a11')

    students = []
    for name in NAMES:
        ctx = browser.new_context(viewport={'width': 1366, 'height': 820}); ctx.add_init_script(INIT)
        pg = ctx.new_page(); pg.on('pageerror', lambda e, n=name: errors.append((n, str(e))))
        pg.goto(f'{BASE}/?code={CODE}')
        pg.fill('input[autocomplete=name]', name)
        pg.get_by_role('button', name='Bắt đầu').click()
        expect(pg.get_by_text('Chờ cô bắt đầu bài thi')).to_be_visible(timeout=10000)
        students.append((ctx, pg))
    s0 = students[0][1]
    expect(s0.locator('header ol')).to_contain_text('Grammatik')
    check('Thanh phần thi của đề A1.1: Grammatik · Lesen · Schreiben, không có Hören', s0.locator('header ol').inner_text().replace('\n', ' ').split() == ['Grammatik', 'Lesen', 'Schreiben'], s0.locator('header ol').inner_text())
    check('Phòng chờ: báo tự chuyển sang Grammatik, không nhắc tai nghe', s0.get_by_text('tự chuyển sang phần Grammatik', exact=False).is_visible() and not s0.get_by_text('tai nghe', exact=False).is_visible())
    check('Tiêu đề trang là tên buổi thi A1.1', s0.get_by_text('A1.1 Abschlussprüfung').first.is_visible())
    s0.screenshot(path=f'{SHOTS}/02_phong_cho.png')

    # ---- Grammatik
    admin.get_by_role('button', name='Bắt đầu bài thi').click()
    check('Hộp xác nhận nói đúng phần đầu là Grammatik', admin.get_by_text('Đồng hồ Grammatik bắt đầu chạy', exact=False).is_visible())
    admin.get_by_role('button', name='Xác nhận').click()
    for ctx, pg in students:
        expect(pg.locator('#q-A11_G01')).to_be_visible(timeout=12000)
    check('Cả lớp vào phần Grammatik', True)
    s0.locator('#q-A11_G14').scroll_into_view_if_needed()
    s0.wait_for_function("() => { const im = [...document.querySelectorAll('#q-A11_G14 img')]; return im.length === 1 && im[0].complete && im[0].naturalWidth > 0; }", timeout=10000)
    check('Câu 14 hiện hình đồng hồ', True)
    s0.screenshot(path=f'{SHOTS}/03_grammatik_dong_ho.png')
    s0.evaluate('window.scrollTo(0,0)'); s0.screenshot(path=f'{SHOTS}/04_grammatik.png')
    for i, (ctx, pg) in enumerate(students):
        for q, v in planned(i, G).items():
            answer(pg, q, v)
    for ctx, pg in students:
        wait_saved(pg)
    ov = admin_rpc(admin, 'exam_admin_overview', {'p_session_id': session_id})['body']
    raws = {a['full_name']: a['raw']['grammatik'] for a in ov['attempts']}
    check('Grammatik tự chấm đúng (22, 21, 20, 19, 18, 17)', [raws[n] for n in NAMES] == [22, 21, 20, 19, 18, 17], str([raws[n] for n in NAMES]))
    admin.wait_for_timeout(3500)
    admin.screenshot(path=f'{SHOTS}/05_admin_theo_doi.png', full_page=True)

    # ---- Lesen: học viên tự bấm sang phần
    for ctx, pg in students:
        pg.get_by_role('button', name='Sang phần Lesen →').click()
        pg.locator('.fixed').get_by_role('button', name='Sang phần Lesen').click()
    for ctx, pg in students:
        expect(pg.locator('#q-A11_L01')).to_be_visible(timeout=12000)
    s0.wait_for_function("() => { const im = [...document.images].filter(i => i.src.startsWith('data:image/webp')); return im.length >= 13 && im.every(i => i.complete && i.naturalWidth > 0); }", timeout=15000)
    check('Lesen: hiện đủ 13 ảnh', True)
    s0.screenshot(path=f'{SHOTS}/06_lesen.png')
    s0.locator('#q-A11_L05').scroll_into_view_if_needed(); s0.screenshot(path=f'{SHOTS}/07_lesen_teil2.png')
    s0.locator('#q-A11_L07').scroll_into_view_if_needed(); s0.screenshot(path=f'{SHOTS}/08_lesen_teil3.png')
    for i, (ctx, pg) in enumerate(students):
        for q, v in planned(i, L).items():
            answer(pg, q, v)
    for ctx, pg in students:
        wait_saved(pg)
    check('Nút Nộp bài chưa hiện ở Lesen (chỉ có ở phần cuối)', s0.get_by_role('button', name='Nộp bài').count() == 0)

    # ---- Schreiben: 5 bạn tự sang, bạn thứ 6 không bấm → hết giờ Lesen trang tự chuyển
    for ctx, pg in students[:5]:
        pg.get_by_role('button', name='Sang phần Schreiben →').click()
        pg.locator('.fixed').get_by_role('button', name='Sang phần Schreiben').click()
    db(f"update exam_attempts set phase_ends_at = now() - interval '25 seconds' where full_name = '{NAMES[5]}' and session_id = '{session_id}'")
    expect(students[5][1].locator('#in-A11_S01')).to_be_visible(timeout=12000)
    check('Hết giờ Lesen: trang tự chuyển sang Schreiben', True)
    for i, (ctx, pg) in enumerate(students):
        expect(pg.locator('#in-A11_S01')).to_be_visible(timeout=12000)
        pg.fill('#in-A11_S01', 'Lyon')
        pg.fill('#in-A11_S02', 'Englisch')
        pg.fill('#in-A11_S03', '6 Monate' if i != 1 else 'sechs Monat')
        pg.locator('#q-A11_S04 input[type=radio]').nth(0 if i != 2 else 2).check()
        pg.fill('#in-A11_S05', ESSAY + NAMES[i])
    for ctx, pg in students:
        wait_saved(pg)
    s0.screenshot(path=f'{SHOTS}/09_schreiben.png')

    # Tình huống lỗi cũ: Ctrl+A rồi gõ đè → hiện nút khôi phục, bấm là lấy lại bài
    s0.wait_for_timeout(1500)
    ta = s0.locator('#in-A11_S05'); ta.scroll_into_view_if_needed(); ta.click()
    ta.press('Control+a'); ta.press('Enter')
    expect(s0.get_by_text('Bạn vừa xoá phần lớn bài viết', exact=False)).to_be_visible(timeout=4000)
    s0.screenshot(path=f'{SHOTS}/10_canh_bao_xoa_bai.png')
    wait_saved(s0)
    att0 = db(f"select a.id from exam_attempts a join exam_sessions s on s.id = a.session_id where s.code='{CODE}' and a.full_name='{NAMES[0]}'")
    hist = int(db(f"select count(*) from exam_response_history where attempt_id='{att0}' and value like 'Lieber Paul%'"))
    check('Server giữ bản cũ của bài viết khi bị xoá', hist >= 1, f'{hist} bản')
    s0.get_by_role('button', name='Khôi phục bài cũ').click()
    expect(ta).to_have_value(ESSAY + NAMES[0])
    wait_saved(s0)
    check('Bấm Khôi phục: bài viết quay lại và được lưu lên server', db(f"select value from exam_responses where attempt_id='{att0}' and block_id='A11_S05'").startswith('Lieber Paul'))

    for ctx, pg in students[:5]:
        pg.get_by_role('button', name='Nộp bài').first.click()
        pg.locator('.fixed').get_by_role('button', name='Nộp bài').click()
        expect(pg.get_by_text('Bài thi đã được nộp')).to_be_visible(timeout=10000)
    # bạn thứ 6: hết giờ Schreiben → bài tự nộp
    db(f"update exam_attempts set phase_ends_at = now() - interval '25 seconds' where full_name = '{NAMES[5]}' and session_id = '{session_id}'")
    expect(students[5][1].get_by_text('Bài thi đã được nộp')).to_be_visible(timeout=12000)
    check('Hết giờ Schreiben: bài tự nộp (time_up)', db(f"select submit_reason from exam_attempts where full_name = '{NAMES[5]}' and session_id = '{session_id}'") == 'time_up')
    check('6/6 đã nộp', db(f"select count(*) from exam_attempts a join exam_sessions s on s.id=a.session_id where s.code='{CODE}' and a.status='submitted'") == '6')

    # ---- Chấm
    admin.wait_for_timeout(3500)
    admin.get_by_role('link', name='Xem & chấm').first.click()
    expect(admin.get_by_text('Schreiben · Teil 1')).to_be_visible()
    check('Teil 1 có 4 mục, gợi ý khớp đủ 4/4', admin.get_by_text('4/4', exact=True).is_visible())
    check('Hiện đề bài Teil 2 cho giáo viên', admin.get_by_text('Sie haben eine neue Wohnung', exact=False).first.is_visible())
    for c in ['lp1', 'lp2', 'lp3']:
        admin.locator(f'[data-crit={c}] button').get_by_text('3', exact=True).click()
    admin.locator('[data-crit=kg] button').get_by_text('1', exact=True).click()
    admin.fill('input[type=number]', '20')
    admin.get_by_role('button', name='Lưu điểm').click()
    expect(admin.get_by_text('Đã lưu điểm', exact=False)).to_be_visible()
    admin.screenshot(path=f'{SHOTS}/11_admin_cham.png', full_page=True)
    res = admin_rpc(admin, 'exam_admin_results', {'p_session_id': session_id})['body']
    r0 = next(x for x in res if x['full_name'] == NAMES[0])
    # Grammatik 22/22 → 25, Lesen 8/8 → 25, Schreiben (4 + 10)/14 → 25, Sprechen 20
    check('HV1: tổng 95 (25 + 25 + 25 + 20)', float(r0['scores']['total']) == 95.0, json.dumps(r0['scores']))
    r1 = next(x for x in res if x['full_name'] == NAMES[1])
    g1 = next(x for x in r1['scores']['sections'] if x['section'] == 'grammatik')
    l1 = next(x for x in r1['scores']['sections'] if x['section'] == 'lesen')
    check('HV2: Grammatik 21/22 → 23,9 · Lesen 7/8 → 21,9', float(g1['points']) == 23.9 and float(l1['points']) == 21.9, f"{g1} {l1}")

    admin.go_back(); admin.wait_for_url(re.compile('/admin/buoi/'))
    admin.get_by_role('button', name='Bảng điểm').click(); admin.wait_for_timeout(1200)
    admin.screenshot(path=f'{SHOTS}/12_bang_diem.png', full_page=True)
    with admin.expect_download() as d1:
        admin.get_by_role('button', name='Xuất Excel').click()
    d1.value.save_as(f'{SHOTS}/ket_qua_a11.xlsx')
    check('Xuất Excel', os.path.getsize(f'{SHOTS}/ket_qua_a11.xlsx') > 2000)

    # ---- Đối chiếu database
    out = db(f"select json_object_agg(a.full_name, (select json_object_agg(r.block_id, r.value) from exam_responses r where r.attempt_id = a.id)) from exam_attempts a join exam_sessions s on s.id=a.session_id where s.code='{CODE}'")
    dbv = json.loads(out)
    mism = []
    for i, n in enumerate(NAMES):
        exp = {**planned(i, G), **planned(i, L), 'A11_S01': 'Lyon', 'A11_S02': 'Englisch',
               'A11_S03': '6 Monate' if i != 1 else 'sechs Monat', 'A11_S04': '9-12' if i != 2 else '17-20'}
        for q, v in exp.items():
            if (dbv.get(n) or {}).get(q) != v: mism.append((n, q, v, (dbv.get(n) or {}).get(q)))
        if not (dbv.get(n) or {}).get('A11_S05', '').startswith('Lieber Paul'): mism.append((n, 'A11_S05'))
    total = sum(len(v or {}) for v in dbv.values())
    check(f'Database: đủ bài làm 6 học viên ({total} câu trả lời), khớp 100%', not mism, str(mism[:4]))
    print('\nBÀI LÀM TRONG DATABASE (A1.1):')
    for n in NAMES:
        d = dbv.get(n) or {}
        print(f"  {n:<18} Gram {''.join(d.get(q, '·') for q in G)}  Lesen {''.join(d.get(q, '·') for q in L)}  T1: {d.get('A11_S01')}|{d.get('A11_S02')}|{d.get('A11_S03')}|{d.get('A11_S04')}  Email: {len(d.get('A11_S05', '').split())} từ")
    check('Không có lỗi JavaScript', not errors, str(errors[:3]))
    browser.close()

fails = [r for r in results if not r[1]]
print(f'\n{len(results) - len(fails)}/{len(results)} PASS')
sys.exit(1 if fails else 0)
