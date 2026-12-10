"""Kiểm tra toàn bộ luồng thi: 1 giáo viên + 6 học viên làm bài đồng thời (Playwright, Chromium)."""
import json, os, re, sys, time
from playwright.sync_api import sync_playwright, expect

BASE = os.environ.get('BASE', 'http://localhost:5173')
SHOTS = os.environ.get('SHOTS', '/home/claude/shots_live_a12')
os.makedirs(SHOTS, exist_ok=True)
KEY = json.load(open('/home/claude/bach-exam/exam-content/a12/exam.json'))['answer_key']
NAMES = ['Nguyễn Minh Anh', 'Trần Bảo Ngọc', 'Lê Hoàng Phúc', 'Phạm Thu Hà', 'Đỗ Quang Huy', 'Vũ Khánh Linh']
CODE = 'TEST26'
H = [f'H{i:02d}' for i in range(1, 16)]
L = [f'L{i:02d}' for i in range(1, 16)]
results = []

def check(name, cond, extra=''):
    results.append((name, bool(cond), extra))
    print(('PASS ' if cond else 'FAIL ') + name + (f' — {extra}' if extra else ''), flush=True)

def wrong(q):
    v = KEY[q]
    if v in ('R', 'F'):
        return 'F' if v == 'R' else 'R'
    opts = 'ab' if q.startswith('L') and 6 <= int(q[1:]) <= 10 else 'abc'
    return [o for o in opts if o != v][0]

# Học viên i trả lời đúng (15 - i) câu đầu mỗi phần, sai i câu cuối; học viên 6 bỏ trống 2 câu
def planned(i, qs):
    out = {}
    for j, q in enumerate(qs):
        if i == 5 and j >= 13:
            continue
        out[q] = KEY[q] if j < 15 - i else wrong(q)
    return out

def answer(page, q, v):
    sec = page.locator(f'#q-{q}')
    sec.scroll_into_view_if_needed()
    if v in ('R', 'F'):
        sec.get_by_role('button', name='Richtig' if v == 'R' else 'Falsch', exact=True).click()
    else:
        idx = 'abc'.index(v)
        sec.locator('button').nth(idx).click()

def wait_saved(page, timeout=15000):
    page.wait_for_function("() => { const a = JSON.parse(localStorage.getItem('bach-exam-attempt') || 'null'); if (!a) return true; return !Object.keys(JSON.parse(localStorage.getItem('bach-exam-pending-' + a.token.slice(0, 16)) || '{}')).length; }", timeout=timeout)

def admin_rpc(page, fn, args):
    return page.evaluate("""async ([fn, args]) => {
      const s = JSON.parse(localStorage.getItem('bach-exam-admin'));
      const r = await fetch(window.__SB_URL + '/rest/v1/rpc/' + fn, {method:'POST', headers:{'content-type':'application/json', apikey: window.__SB_KEY, authorization: 'Bearer ' + s.access_token}, body: JSON.stringify(args)});
      return {status: r.status, body: await r.json().catch(() => null)};
    }""", [fn, args])

def student_rpc(page, fn, args):
    return page.evaluate("""async ([fn, args]) => {
      const r = await fetch(window.__SB_URL + '/rest/v1/rpc/' + fn, {method:'POST', headers:{'content-type':'application/json', apikey: window.__SB_KEY, authorization: 'Bearer ' + window.__SB_KEY}, body: JSON.stringify(args)});
      return {status: r.status, body: await r.json().catch(() => null)};
    }""", [fn, args])

env = dict(l.strip().split('=', 1) for l in open(os.path.join(os.path.dirname(__file__), '..', '.env.local')) if '=' in l)
INIT = f"window.__SB_URL = {json.dumps(env['VITE_SUPABASE_URL'])}; window.__SB_KEY = {json.dumps(env['VITE_SUPABASE_ANON_KEY'])};"

with sync_playwright() as p:
    browser = p.chromium.launch()
    # ---------- Giáo viên
    actx = browser.new_context(viewport={'width': 1440, 'height': 900}, accept_downloads=True)
    actx.add_init_script(INIT)
    admin = actx.new_page()
    errors = []
    admin.on('pageerror', lambda e: errors.append(('admin', str(e))))
    admin.goto(f'{BASE}/admin')
    admin.fill('input[type=email]', 'gv@bach.test')
    admin.fill('input[type=password]', 'sai-mat-khau')
    admin.click('button[type=submit]')
    expect(admin.get_by_text('Sai email hoặc mật khẩu.')).to_be_visible()
    check('Admin: sai mật khẩu bị từ chối', True)
    admin.fill('input[type=password]', 'matkhau123')
    admin.click('button[type=submit]')
    expect(admin.get_by_text('Tạo buổi thi mới')).to_be_visible()
    admin.get_by_role('button', name=re.compile('^A1.2')).click()
    inputs = admin.locator('form input')
    inputs.nth(1).fill(CODE)
    admin.get_by_role('button', name='Tạo buổi thi').click()
    admin.wait_for_url(re.compile(r'/admin/buoi/'))
    expect(admin.get_by_text(CODE).first).to_be_visible()
    session_id = admin.url.rsplit('/', 1)[1]
    check('Admin: tạo buổi thi với mã ' + CODE, True)

    # ---------- 6 học viên vào phòng
    students = []
    for i, name in enumerate(NAMES):
        ctx = browser.new_context(viewport={'width': 1366, 'height': 820})
        ctx.add_init_script(INIT)
        pg = ctx.new_page()
        pg.on('pageerror', lambda e, n=name: errors.append((n, str(e))))
        pg.goto(f'{BASE}/?code={CODE}')
        if i == 0:
            pg.screenshot(path=f'{SHOTS}/01_trang_dau.png')
        pg.fill('input[autocomplete=name]', name)
        pg.get_by_role('button', name='Bắt đầu').click()
        expect(pg.get_by_text('Chờ cô bắt đầu bài thi')).to_be_visible(timeout=10000)
        students.append((ctx, pg))
    students[0][1].screenshot(path=f'{SHOTS}/02_phong_cho.png')
    check('6 học viên vào phòng chờ', True)

    # Học viên thứ 7 bị chặn, trùng tên bị chặn
    c7 = browser.new_context(); c7.add_init_script(INIT); p7 = c7.new_page()
    p7.goto(f'{BASE}/?code={CODE}'); p7.fill('input[autocomplete=name]', 'Người Thứ Bảy'); p7.get_by_role('button', name='Bắt đầu').click()
    expect(p7.get_by_text('Buổi thi đã đủ số học viên.')).to_be_visible()
    check('Học viên thứ 7 bị chặn (tối đa 6)', True)
    p7.goto(f'{BASE}/?code=SAIMA1'); p7.fill('input[autocomplete=name]', 'Ai Đó'); p7.get_by_role('button', name='Bắt đầu').click()
    expect(p7.get_by_text('Mã bài thi không đúng', exact=False)).to_be_visible()
    check('Sai mã thi bị từ chối', True)
    c7.close()

    admin.wait_for_timeout(3500)
    expect(admin.locator('tbody tr')).to_have_count(6)
    check('Admin thấy đủ 6 học viên', True)

    # ---------- Bảo mật trước khi thi
    s0 = students[0][1]
    r = student_rpc(s0, 'exam_admin_results', {'p_session_id': session_id})
    check('Học viên gọi hàm giáo viên bị chặn', r['status'] == 400, str(r['body'])[:90])
    r = s0.evaluate("""async () => {
      const r = await fetch(window.__SB_URL + '/rest/v1/exam_answer_keys?select=*', {headers:{apikey: window.__SB_KEY, authorization:'Bearer '+window.__SB_KEY}}); return {status: r.status, body: await r.json()}; }""")
    check('Học viên đọc bảng đáp án bị chặn', r['status'] != 200 or r['body'] == [], str(r)[:90])
    tok0 = json.loads(s0.evaluate("localStorage.getItem('bach-exam-attempt')"))['token']
    r = student_rpc(s0, 'exam_section', {'p_token': tok0})
    check('Trước giờ thi: chưa nhận được đề', r['body']['section'] is None and r['body']['blocks'] == [])

    # ---------- Hören
    admin.get_by_role('button', name='Bắt đầu bài thi').click()
    admin.get_by_role('button', name='Xác nhận').click()
    for ctx, pg in students:
        expect(pg.locator('#q-H01')).to_be_visible(timeout=12000)
    check('Cả lớp tự chuyển sang Hören', True)
    s0.wait_for_function("() => { const im = [...document.images].filter(i => i.src.startsWith('data:image/webp')); return im.length >= 21 && im.every(i => i.complete && i.naturalWidth > 0); }", timeout=15000)
    check('Ảnh Hören hiển thị đủ (21 ảnh)', True)
    s0.screenshot(path=f'{SHOTS}/03_hoeren.png')
    s0.locator('#q-H11').scroll_into_view_if_needed()

    r = student_rpc(s0, 'exam_section', {'p_token': tok0})['body']
    check('Đang Hören: chỉ nhận ảnh/câu của Hören', len(r['images']) == 21 and all(k.startswith('hoeren/') for k in r['images']) and all(b['id'].startswith('H') for b in r['blocks']),
          f"{len(r['images'])} ảnh, ví dụ {list(r['images'])[:2]}, khối {[b['id'] for b in r['blocks']][:3]}")
    r = student_rpc(s0, 'exam_state', {'p_token': 'token-gia-mao'})
    check('Token giả bị từ chối', r['body'].get('message') == 'ATTEMPT_NOT_FOUND')
    r = student_rpc(s0, 'exam_save', {'p_token': tok0, 'p_values': {'L01': 'R'}})
    check('Không ghi được câu Lesen khi đang Hören', r['body'].get('message') == 'WRONG_SECTION', str(r['body']))
    r = student_rpc(s0, 'exam_section', {'p_token': tok0})
    body = dict(r['body']); body.pop('images')
    check('Dữ liệu đề gửi về không chứa đáp án', 'correct' not in json.dumps(body) and 'answer' not in json.dumps(body).lower())

    # học viên 4 mất mạng giữa chừng
    for i, (ctx, pg) in enumerate(students):
        plan = planned(i, H)
        qs = list(plan.items())
        if i == 3:
            for q, v in qs[:5]:
                answer(pg, q, v)
            wait_saved(pg)
            ctx.set_offline(True)
            for q, v in qs[5:10]:
                answer(pg, q, v)
            pg.wait_for_timeout(1500)
            expect(pg.get_by_text('Mất kết nối', exact=False).first).to_be_visible(timeout=8000)
            pg.screenshot(path=f'{SHOTS}/04_mat_mang.png')
            pg.reload() if False else None
            ctx.set_offline(False)
            for q, v in qs[10:]:
                answer(pg, q, v)
        elif i == 2:
            for q, v in qs[:8]:
                answer(pg, q, v)
            wait_saved(pg)
            pg.reload()
            expect(pg.locator('#q-H01')).to_be_visible(timeout=10000)
            for q, v in qs[8:]:
                answer(pg, q, v)
        else:
            for q, v in qs:
                answer(pg, q, v)
    for ctx, pg in students:
        wait_saved(pg, 30000)
    check('Học viên 4: mất mạng rồi có lại, đáp án tự gửi', True)
    pg3 = students[2][1]
    sel = pg3.locator('#q-H01 button').nth('abc'.index(KEY['H01']))
    check('Học viên 3: tải lại trang không mất đáp án', 'border-bblue' in (sel.get_attribute('class') or ''))
    s0.locator('#q-H07').scroll_into_view_if_needed()
    s0.screenshot(path=f'{SHOTS}/05_hoeren_teil2.png')

    admin.wait_for_timeout(3500)
    admin.screenshot(path=f'{SHOTS}/06_admin_theo_doi.png', full_page=True)
    ov = admin_rpc(admin, 'exam_admin_overview', {'p_session_id': session_id})['body']
    by = {a['full_name']: a for a in ov['attempts']}
    ok = all(by[n]['raw']['hoeren'] == 15 - i for i, n in enumerate(NAMES))
    check('Điểm Hören tự chấm đúng cho 6 học viên', ok, str([by[n]['raw']['hoeren'] for n in NAMES]))
    check('Admin thấy câu còn trống của HV6 (14, 15)', by[NAMES[5]]['missing']['hoeren'] == [14, 15], str(by[NAMES[5]]['missing'].get('hoeren')))

    # ---------- hết giờ: khoá ghi
    admin.get_by_role('button', name='Hết giờ ngay').click()
    admin.get_by_role('button', name='Xác nhận').click()
    expect(s0.get_by_text('đã hết giờ', exact=False).first).to_be_visible(timeout=10000)
    check('Hết giờ: giao diện học viên khoá', s0.locator('#q-H01 button').first.is_disabled())
    admin.wait_for_timeout(21500)
    r = student_rpc(s0, 'exam_save', {'p_token': tok0, 'p_values': {'H01': 'a'}})
    check('Hết giờ: server từ chối ghi đáp án Hören', r['body'].get('message') in ('PHASE_CLOSED', 'WRONG_SECTION'), str(r['body']))

    # ---------- Lesen: hết giờ Hören thì cả lớp tự sang Lesen
    for ctx, pg in students:
        expect(pg.locator('#q-L01')).to_be_visible(timeout=12000)
    s0.wait_for_function("() => { const im = [...document.images].filter(i => i.src.startsWith('data:image/webp')); return im.length >= 20 && im.every(i => i.complete && i.naturalWidth > 0); }", timeout=15000)
    check('Ảnh Lesen hiển thị đủ (20 ảnh)', True)
    s0.screenshot(path=f'{SHOTS}/07_lesen.png')
    for i, (ctx, pg) in enumerate(students):
        for q, v in planned(i, L).items():
            answer(pg, q, v)
    for ctx, pg in students:
        wait_saved(pg, 30000)
    s0.locator('#q-L06').scroll_into_view_if_needed(); s0.screenshot(path=f'{SHOTS}/08_lesen_teil2.png')
    s0.locator('#q-L12').scroll_into_view_if_needed(); s0.screenshot(path=f'{SHOTS}/09_lesen_teil3.png')
    check('Lesen: 6 học viên làm xong', True)

    # HV5 đổi máy giữa giờ: giáo viên bấm "Cho vào lại", HV5 vào lại trên máy mới
    ov = admin_rpc(admin, 'exam_admin_overview', {'p_session_id': session_id})['body']
    a5 = [a for a in ov['attempts'] if a['full_name'] == NAMES[4]][0]
    old_ctx, old_pg = students[4]
    nctx = browser.new_context(viewport={'width': 1366, 'height': 820}); nctx.add_init_script(INIT); npg = nctx.new_page()
    npg.goto(f'{BASE}/?code={CODE}'); npg.fill('input[autocomplete=name]', NAMES[4]); npg.get_by_role('button', name='Bắt đầu').click()
    expect(npg.get_by_text('Tên này đã có trong buổi thi', exact=False)).to_be_visible()
    check('Đổi máy khi chưa được phép: bị chặn', True)
    admin_rpc(admin, 'exam_admin_attempt_action', {'p_attempt_id': a5['id'], 'p_action': 'allow_rejoin'})
    npg.get_by_role('button', name='Bắt đầu').click()
    expect(npg.locator('#q-L01')).to_be_visible(timeout=10000)
    sel = npg.locator('#q-L06 button').nth('ab'.index(KEY['L06']))
    check('Đổi máy: máy mới thấy lại đáp án đã làm', 'border-bblue' in (sel.get_attribute('class') or ''))
    old_pg.wait_for_timeout(3500)
    check('Đổi máy: máy cũ bị đăng xuất khỏi bài', old_pg.get_by_text('Không tìm thấy bài làm', exact=False).is_visible())
    old_ctx.close(); students[4] = (nctx, npg)

    # ---------- Schreiben
    for ctx, pg in students:
        pg.get_by_role('button', name='Sang phần Schreiben →').click()
        pg.locator('.fixed').get_by_role('button', name='Sang phần Schreiben').click()
    essay = 'Sehr geehrte Damen und Herren,\nich komme im August nach Dresden. Bitte schicken Sie mir Informationen über das Kulturprogramm, Filme und Museen. Haben Sie auch Hoteladressen?\nMit freundlichen Grüßen\n'
    for i, (ctx, pg) in enumerate(students):
        expect(pg.locator('#in-S01')).to_be_visible(timeout=12000)
        pg.fill('#in-S01', '4' if i != 1 else 'drei')
        pg.fill('#in-S02', '2')
        pg.fill('#in-S03', 'Seeheim')
        pg.locator('#q-S04 input[type=radio]').nth(0 if i != 2 else 1).check()
        pg.fill('#in-S05', 'Sonntag')
        pg.fill('#in-S06', essay + NAMES[i])
    for ctx, pg in students:
        wait_saved(pg, 30000)
    s0.screenshot(path=f'{SHOTS}/10_schreiben.png')
    s0.locator('#q-S06').scroll_into_view_if_needed(); s0.screenshot(path=f'{SHOTS}/11_schreiben_teil2.png')
    pg3.reload()
    expect(pg3.locator('#in-S06')).to_have_value(essay + NAMES[2], timeout=10000)
    check('Schreiben: bài viết còn nguyên sau khi tải lại', True)

    for i, (ctx, pg) in enumerate(students[:5]):
        pg.get_by_role('button', name='Nộp bài').first.click()
        if i == 0:
            pg.screenshot(path=f'{SHOTS}/12_xac_nhan_nop.png')
        pg.locator('.fixed').get_by_role('button', name='Nộp bài').click()
        expect(pg.get_by_text('Bài thi đã được nộp')).to_be_visible(timeout=10000)
    s0.screenshot(path=f'{SHOTS}/13_da_nop.png')
    r = student_rpc(s0, 'exam_save', {'p_token': tok0, 'p_values': {'S01': '9'}})
    check('Sau khi nộp: không sửa được', r['body'].get('message') == 'ALREADY_SUBMITTED', str(r['body']))
    s0.reload(); expect(s0.get_by_text('Bài thi đã được nộp')).to_be_visible(timeout=10000)
    check('Sau khi nộp: tải lại vẫn ở màn hình đã nộp, không hiện đáp án', 'Richtig' not in s0.content())

    admin.get_by_role('button', name='Kết thúc bài thi').click()
    admin.get_by_role('button', name='Xác nhận').click()
    expect(students[5][1].get_by_text('Bài thi đã được nộp')).to_be_visible(timeout=12000)
    check('Kết thúc: bài HV6 chưa nộp được thu tự động', True)

    # ---------- Chấm điểm
    admin.wait_for_timeout(3500)
    admin.get_by_role('link', name='Xem & chấm').first.click()
    expect(admin.get_by_text('Schreiben · Teil 1')).to_be_visible()
    for c, v in [('lp1', '3'), ('lp2', '3'), ('lp3', '1,5'), ('kg', '1')]:
        admin.locator(f'[data-crit={c}] button').get_by_text(v, exact=True).click()
    admin.fill('input[type=number]', '20')
    admin.get_by_role('button', name='Lưu điểm').click()
    expect(admin.get_by_text('Đã lưu điểm', exact=False)).to_be_visible()
    admin.screenshot(path=f'{SHOTS}/14_admin_cham_bai.png', full_page=True)
    res = admin_rpc(admin, 'exam_admin_results', {'p_session_id': session_id})['body']
    r0 = [x for x in res if x['full_name'] == NAMES[0]][0]
    # 15/15 → 25, 15/15 → 25, T1 5 + T2 8.5 = 13.5 → 22.5, Sprechen 20 → 92.5
    check('Tổng điểm HV1 = 92,5', float(r0['scores']['total']) == 92.5, str(r0['scores']['total']))
    r1 = [x for x in res if x['full_name'] == NAMES[1]][0]
    h1 = [x for x in r1['scores']['sections'] if x['section'] == 'hoeren'][0]
    check('HV2: Hören 14/15 → 23,3', float(h1['points']) == 23.3, str(h1))

    admin.go_back(); admin.wait_for_url(re.compile('/admin/buoi/'))
    admin.get_by_role('button', name='Bảng điểm').click()
    admin.wait_for_timeout(1200)
    admin.screenshot(path=f'{SHOTS}/15_admin_bang_diem.png', full_page=True)
    with admin.expect_download() as d1:
        admin.get_by_role('button', name='Xuất Excel').click()
    d1.value.save_as(f'{SHOTS}/ket_qua.xlsx')
    with admin.expect_download() as d2:
        admin.get_by_role('button', name='Xuất CSV').click()
    d2.value.save_as(f'{SHOTS}/ket_qua.csv')
    check('Xuất Excel và CSV', os.path.getsize(f'{SHOTS}/ket_qua.xlsx') > 2000 and os.path.getsize(f'{SHOTS}/ket_qua.csv') > 200)

    # ---------- Đối chiếu trực tiếp trong database: bài làm có được lưu đủ không
    import subprocess
    out = subprocess.run(['psql', '-h', '/tmp', '-p', '54329', '-U', 'postgres', '-d', 'bach', '-tAc',
        "select json_object_agg(a.full_name, (select json_object_agg(r.block_id, r.value) from exam_responses r where r.attempt_id = a.id)) from exam_attempts a where a.session_id = '" + session_id + "'"],
        capture_output=True, text=True).stdout.strip()
    db = {k: (v or {}) for k, v in json.loads(out).items()}
    mism = []
    for i, n in enumerate(NAMES):
        exp = {**planned(i, H), **planned(i, L), 'S01': '4' if i != 1 else 'drei', 'S02': '2', 'S03': 'Seeheim',
               'S04': 'Bar' if i != 2 else 'Kreditkarte', 'S05': 'Sonntag'}
        for q, v in exp.items():
            if db.get(n, {}).get(q) != v: mism.append((n, q, v, db.get(n, {}).get(q)))
        if not db.get(n, {}).get('S06', '').startswith('Sehr geehrte'): mism.append((n, 'S06', 'essay', db.get(n, {}).get('S06', '')[:20]))
    total = sum(len(v) for v in db.values())
    check(f'Database: đủ bài làm của 6 học viên ({total} câu trả lời), khớp 100% với những gì học viên đã chọn', not mism, str(mism[:4]))
    st = subprocess.run(['psql', '-h', '/tmp', '-p', '54329', '-U', 'postgres', '-d', 'bach', '-tAc',
        "select count(*) filter (where status='submitted') from exam_attempts where session_id = '" + session_id + "'"], capture_output=True, text=True).stdout.strip()
    check('Database: 6/6 bài ở trạng thái đã nộp', st == '6', st)
    print('\nBÀI LÀM TRONG DATABASE:')
    for n in NAMES:
        d = db.get(n, {})
        h = ''.join(d.get(q, '·') for q in H); l = ''.join(d.get(q, '·') for q in L)
        print(f'  {n:<18} Hören {h}  Lesen {l}  S1-5: {d.get("S01")}|{d.get("S02")}|{d.get("S03")}|{d.get("S04")}|{d.get("S05")}  Email: {len(d.get("S06","").split())} từ')

    check('Không có lỗi JavaScript', not errors, str(errors[:3]))
    browser.close()

fails = [r for r in results if not r[1]]
print(f'\n{len(results) - len(fails)}/{len(results)} PASS')
sys.exit(1 if fails else 0)
