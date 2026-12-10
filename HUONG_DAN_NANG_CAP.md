# Nâng cấp thi.bachinstitut.vn: thêm đề A1.1 (10/12/2026)

Bản này dựa trên **đúng code và database đang chạy** (bản Design, export ngày 10/12).

**Giữ nguyên cách thi hiện tại:**
- Cô bấm "Bắt đầu bài thi" một lần.
- Học viên tự bấm sang phần tiếp theo.
- Hết giờ thì trang tự chuyển phần; hết giờ phần cuối thì bài tự nộp.

**Thêm mới:**
- Đề **A1.1**: Wortschatz & Grammatik (22 câu) → Lesen (8 câu) → Schreiben (form 4 ô + email). Khi tạo buổi thi, cô chọn đề A1.1 hoặc A1.2.
- **Chống mất bài viết:** nếu học viên lỡ xoá phần lớn bài Schreiben (ví dụ Ctrl+A rồi Enter), trang hiện nút "Khôi phục bài cũ". Server cũng giữ các bản cũ, nên ở trang chấm cô có thể khôi phục lại.

Dữ liệu A1.2 cũ (đề, ảnh, buổi thi, bài làm, điểm) **không bị đụng tới**.

## Bước 1: chạy SQL (Supabase → project bach-institut → SQL Editor)

Chạy lần lượt từng file trong thư mục `supabase/`. Với mỗi file: bấm New query, dán toàn bộ nội dung file, rồi bấm Run.

| File | Kết quả phải thấy |
|---|---|
| `05_nang_cap_A11.sql` | `Nâng cấp xong: 2 đề, … buổi thi cũ giữ nguyên, … bài làm cũ giữ nguyên` |
| `06_de_A11.sql` | `Bước 2 xong: đề a11 có 47 khối, 34 đáp án` |
| `07_anh_A11_1_of_3.sql` | `Đề A1.1 đã có 10/15 ảnh` |
| `07_anh_A11_2_of_3.sql` | `… 14/15 ảnh` |
| `07_anh_A11_3_of_3.sql` | `… 15/15 ảnh` |

- Nên chạy SQL **trước** khi cập nhật web. Web cũ vẫn chạy bình thường với SQL mới.
- Chạy lại một file nhiều lần cũng không sao.
- Không chạy các file SQL cũ (01–04) nữa.

## Bước 2: cập nhật code web

Thay code trong project bằng code trong zip này, rồi deploy lại Netlify (giống mọi lần).

Các file đã sửa so với bản đang chạy:
- `src/lib/format.js`
- `src/lib/errors.js`
- `src/lib/useExam.js`
- `src/pages/ExamPage.jsx`
- `src/pages/StartPage.jsx`
- `src/components/Blocks.jsx`
- `src/admin/SessionsPage.jsx`
- `src/admin/SessionPage.jsx`
- `src/admin/AttemptPage.jsx`
- `src/admin/exportResults.js`

Phần giao diện (logo, màu, kích thước) giữ nguyên theo bản Design.

## Bước 3: thử nhanh trước buổi thi

1. Vào /admin, tạo buổi thi, chọn **A1.1**, mã ví dụ `THU01`.
2. Dùng điện thoại vào link, nhập tên, rồi bấm "Bắt đầu bài thi" ở máy cô.
3. Kiểm tra:
   - Phần Grammatik hiện ra, có hình đồng hồ ở câu 14.
   - Bấm "Sang phần Lesen" thì thấy ảnh.
   - Vào Schreiben, viết vài câu, nộp bài.
4. Xoá buổi `THU01` sau khi thử.

## Đã kiểm tra

Đã dựng lại database giống hệt bản đang chạy trên máy test, kèm dữ liệu cũ (một buổi đã thi xong và một buổi đang thi dở), rồi chạy file nâng cấp và thử như sau:

- **Đề A1.1, 6 học viên: 23/23 PASS.**
  - Học viên tự chuyển phần.
  - Hết giờ Lesen thì trang tự chuyển; hết giờ Schreiben thì bài tự nộp.
  - Lỗi Ctrl+A: bấm khôi phục lấy lại được bài.
  - Điểm tự chấm đúng; xuất được Excel.
  - Database lưu đủ 206 câu trả lời, khớp 100%.
- **Đề A1.2, 6 học viên: 36/36 PASS.**
  - Hết giờ Hören thì cả lớp tự sang Lesen.
  - Cho vào lại khi đổi máy, mất mạng rồi có lại, tải lại trang: đều không mất bài.
  - Database lưu đủ 232 câu trả lời, khớp 100%.
- **Dữ liệu cũ:**
  - Buổi A1.2 tháng 11 vẫn xem điểm và chấm bài bình thường.
  - Học viên đang thi dở vẫn làm tiếp được.
- **Bảo mật:** code web gửi cho học viên không chứa đáp án của cả 2 đề.

Cách chạy lại các bài thử: đọc `tests/live/reset-db.sh`, `tests/e2e_live_a11.py` và `tests/e2e_live_a12.py`.

## Còn chờ cô duyệt (đề A1.1)

- Đáp án 22 câu Grammatik: Bach tự soạn (xem `DE_A11.md`).
- Đề email Schreiben Teil 2: Bach tự viết, đề gốc có nội dung vượt phạm vi A1.1.
